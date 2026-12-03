-- Masar 2.0 — goal planning modes, safe plan reset/retain, and deposit history management.
-- Apply AFTER 004_smart_goal_installments.sql on the existing production schema.
-- Additive and transactional. Existing deposits are retained by default.
BEGIN;

ALTER TABLE public.goals
  ADD COLUMN IF NOT EXISTS plan_mode text NOT NULL DEFAULT 'target',
  ADD COLUMN IF NOT EXISTS monthly_amount numeric(14,2);

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='goals_plan_mode_check') THEN
    ALTER TABLE public.goals ADD CONSTRAINT goals_plan_mode_check CHECK (plan_mode IN ('target','monthly'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='goals_monthly_amount_check') THEN
    ALTER TABLE public.goals ADD CONSTRAINT goals_monthly_amount_check CHECK (monthly_amount IS NULL OR monthly_amount > 0);
  END IF;
END $$;

-- Store the actual deposit identity/date in the app's history list (existing rows unaffected).
CREATE INDEX IF NOT EXISTS idx_goal_deposits_owner_goal_date
  ON public.goal_deposits(user_id,goal_id,created_at DESC);

-- Fixed-monthly mode keeps the user's chosen monthly amount; target mode divides
-- the remaining balance across the remaining unpaid months.
CREATE OR REPLACE FUNCTION public.fn_refresh_goal_installments(p_goal_id bigint)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_goal public.goals%ROWTYPE;
  v_balance numeric(14,2);
  v_open integer;
  v_base numeric(14,2);
  v_last numeric(14,2);
BEGIN
  SELECT * INTO v_goal FROM public.goals
  WHERE id=p_goal_id AND user_id=(SELECT auth.uid()) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Goal not found' USING ERRCODE='P0002'; END IF;

  INSERT INTO public.goal_installments(goal_id,user_id,month_idx)
  SELECT v_goal.id,v_goal.user_id,v_goal.start_month_idx+n
  FROM generate_series(0,v_goal.months-1) AS n
  ON CONFLICT(goal_id,month_idx) DO NOTHING;

  -- Keep paid history intact; only remove unpaid rows outside the new window.
  DELETE FROM public.goal_installments
  WHERE goal_id=v_goal.id AND paid_at IS NULL
    AND (month_idx<v_goal.start_month_idx OR month_idx>=v_goal.start_month_idx+v_goal.months);

  SELECT GREATEST(0,v_goal.target-v_goal.initial_amount-COALESCE(SUM(d.amount),0))
  INTO v_balance FROM public.goal_deposits d WHERE d.goal_id=v_goal.id;
  v_balance:=COALESCE(v_balance,GREATEST(0,v_goal.target-v_goal.initial_amount));

  SELECT COUNT(*) INTO v_open FROM public.goal_installments
  WHERE goal_id=v_goal.id AND paid_at IS NULL
    AND month_idx>=v_goal.start_month_idx AND month_idx<v_goal.start_month_idx+v_goal.months;
  IF v_open<=0 THEN RETURN; END IF;

  IF v_goal.plan_mode='monthly' AND v_goal.monthly_amount IS NOT NULL THEN
    v_base:=v_goal.monthly_amount;
  ELSE
    v_base:=floor((v_balance/v_open)*100)/100;
  END IF;
  v_last:=GREATEST(0,v_balance-(v_base*(v_open-1)));

  WITH ordered AS (
    SELECT id,row_number() OVER(ORDER BY month_idx) rn,count(*) OVER() total
    FROM public.goal_installments
    WHERE goal_id=v_goal.id AND paid_at IS NULL
      AND month_idx>=v_goal.start_month_idx AND month_idx<v_goal.start_month_idx+v_goal.months
  )
  UPDATE public.goal_installments gi
  SET planned_amount=CASE WHEN ordered.rn=ordered.total THEN v_last ELSE v_base END
  FROM ordered WHERE gi.id=ordered.id;
END $$;

-- One atomic plan update: user chooses to retain deposits or reset all goal savings.
CREATE OR REPLACE FUNCTION public.fn_update_goal_plan(
  p_goal_id bigint,
  p_name text,
  p_target numeric,
  p_months integer,
  p_start_month_idx integer,
  p_plan_mode text,
  p_monthly_amount numeric,
  p_keep_deposits boolean
) RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_uid uuid := (SELECT auth.uid()); v_goal public.goals%ROWTYPE; v_balance numeric(14,2);
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='28000'; END IF;
  IF p_name IS NULL OR length(trim(p_name))=0 OR p_target IS NULL OR p_target<=0 OR p_months IS NULL OR p_months<1 OR p_start_month_idx IS NULL THEN
    RAISE EXCEPTION 'Invalid goal plan details' USING ERRCODE='22023';
  END IF;
  IF p_plan_mode NOT IN ('target','monthly') OR (p_plan_mode='monthly' AND (p_monthly_amount IS NULL OR p_monthly_amount<=0)) THEN
    RAISE EXCEPTION 'Invalid savings plan mode or monthly amount' USING ERRCODE='22023';
  END IF;
  SELECT * INTO v_goal FROM public.goals WHERE id=p_goal_id AND user_id=v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Goal not found' USING ERRCODE='P0002'; END IF;

  IF NOT COALESCE(p_keep_deposits,true) THEN
    DELETE FROM public.goal_deposits WHERE goal_id=p_goal_id AND user_id=v_uid;
    UPDATE public.goal_installments SET paid_amount=0,paid_at=NULL,deposit_id=NULL
    WHERE goal_id=p_goal_id AND user_id=v_uid;
    UPDATE public.goals SET initial_amount=0 WHERE id=p_goal_id AND user_id=v_uid;
  END IF;

  UPDATE public.goals SET name=trim(p_name),target=p_target,months=p_months,
    start_month_idx=p_start_month_idx,plan_mode=p_plan_mode,
    monthly_amount=CASE WHEN p_plan_mode='monthly' THEN p_monthly_amount ELSE NULL END
  WHERE id=p_goal_id AND user_id=v_uid;

  PERFORM public.fn_refresh_goal_installments(p_goal_id);
  SELECT initial_amount+COALESCE((SELECT SUM(amount) FROM public.goal_deposits WHERE goal_id=p_goal_id),0)
  INTO v_balance FROM public.goals WHERE id=p_goal_id AND user_id=v_uid;
  RETURN COALESCE(v_balance,0);
END $$;

-- Edit an existing deposit from its history. Installment-linked rows stay in sync.
CREATE OR REPLACE FUNCTION public.fn_update_goal_deposit(p_deposit_id bigint,p_amount numeric)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_uid uuid := (SELECT auth.uid()); v_deposit public.goal_deposits%ROWTYPE; v_balance numeric(14,2);
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='28000'; END IF;
  IF p_amount IS NULL OR p_amount<=0 OR p_amount<>round(p_amount,2) THEN RAISE EXCEPTION 'Invalid deposit amount' USING ERRCODE='22023'; END IF;
  SELECT * INTO v_deposit FROM public.goal_deposits WHERE id=p_deposit_id AND user_id=v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deposit not found' USING ERRCODE='P0002'; END IF;
  UPDATE public.goal_deposits SET amount=p_amount WHERE id=p_deposit_id AND user_id=v_uid;
  IF v_deposit.installment_id IS NOT NULL THEN
    UPDATE public.goal_installments SET paid_amount=p_amount,paid_at=COALESCE(paid_at,now())
    WHERE id=v_deposit.installment_id AND user_id=v_uid;
  END IF;
  PERFORM public.fn_refresh_goal_installments(v_deposit.goal_id);
  SELECT initial_amount+COALESCE((SELECT SUM(amount) FROM public.goal_deposits WHERE goal_id=v_deposit.goal_id),0)
  INTO v_balance FROM public.goals WHERE id=v_deposit.goal_id AND user_id=v_uid;
  RETURN COALESCE(v_balance,0);
END $$;

CREATE OR REPLACE FUNCTION public.fn_delete_goal_deposit(p_deposit_id bigint)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_uid uuid := (SELECT auth.uid()); v_deposit public.goal_deposits%ROWTYPE; v_balance numeric(14,2);
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required' USING ERRCODE='28000'; END IF;
  SELECT * INTO v_deposit FROM public.goal_deposits WHERE id=p_deposit_id AND user_id=v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Deposit not found' USING ERRCODE='P0002'; END IF;
  IF v_deposit.installment_id IS NOT NULL THEN
    UPDATE public.goal_installments SET paid_amount=0,paid_at=NULL,deposit_id=NULL
    WHERE id=v_deposit.installment_id AND user_id=v_uid;
  END IF;
  DELETE FROM public.goal_deposits WHERE id=p_deposit_id AND user_id=v_uid;
  PERFORM public.fn_refresh_goal_installments(v_deposit.goal_id);
  SELECT initial_amount+COALESCE((SELECT SUM(amount) FROM public.goal_deposits WHERE goal_id=v_deposit.goal_id),0)
  INTO v_balance FROM public.goals WHERE id=v_deposit.goal_id AND user_id=v_uid;
  RETURN COALESCE(v_balance,0);
END $$;

REVOKE ALL ON FUNCTION public.fn_update_goal_plan(bigint,text,numeric,integer,integer,text,numeric,boolean) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.fn_update_goal_deposit(bigint,numeric) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.fn_delete_goal_deposit(bigint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.fn_update_goal_plan(bigint,text,numeric,integer,integer,text,numeric,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_update_goal_deposit(bigint,numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_delete_goal_deposit(bigint) TO authenticated;

COMMIT;
