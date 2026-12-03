-- Masar 2.0 — Smart Goal Installments (corrected migration)
-- Target: the EXISTING IDKHAR2.0 schema used by the current index.html.
-- Requires: goals(id,user_id,target,initial_amount,months,start_month_idx)
--           goal_deposits(id,goal_id,user_id,amount,month_idx,created_at)
-- Safe to re-run. Existing deposits are not discarded: reversals are archived.
-- Run in Supabase SQL Editor using the project database owner.
BEGIN;

-- 1) Installment linkage.
ALTER TABLE public.goal_deposits
  ADD COLUMN IF NOT EXISTS installment_id bigint;

CREATE TABLE IF NOT EXISTS public.goal_installments (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  goal_id bigint NOT NULL REFERENCES public.goals(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  month_idx integer NOT NULL,
  planned_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (planned_amount >= 0),
  paid_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (paid_amount >= 0),
  paid_at timestamptz,
  deposit_id bigint,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT goal_installments_goal_month_unique UNIQUE (goal_id, month_idx)
);

-- The current frontend inserts a month row without passing user_id.
-- Default it safely from the authenticated JWT; RLS below still validates ownership.
ALTER TABLE public.goal_installments
  ALTER COLUMN user_id SET DEFAULT auth.uid();

-- Preserve user-entered monthly plan amounts when the remaining balance is recalculated.
ALTER TABLE public.goal_installments
  ADD COLUMN IF NOT EXISTS is_manual boolean NOT NULL DEFAULT false;

-- Archive reversed deposits so cancelling a paid month does not erase its audit trail.
CREATE TABLE IF NOT EXISTS public.goal_deposit_reversals (
  original_deposit_id bigint PRIMARY KEY,
  goal_id bigint NOT NULL,
  user_id uuid NOT NULL,
  amount numeric(14,2) NOT NULL CHECK (amount > 0),
  month_idx integer NOT NULL,
  original_created_at timestamptz NOT NULL,
  reversed_at timestamptz NOT NULL DEFAULT now()
);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conname = 'goal_deposits_installment_fk'
      AND conrelid = 'public.goal_deposits'::regclass
  ) THEN
    ALTER TABLE public.goal_deposits
      ADD CONSTRAINT goal_deposits_installment_fk
      FOREIGN KEY (installment_id)
      REFERENCES public.goal_installments(id)
      ON DELETE SET NULL;
  END IF;
END
$$;

CREATE UNIQUE INDEX IF NOT EXISTS goal_deposits_installment_unique
  ON public.goal_deposits(installment_id)
  WHERE installment_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_goal_installments_owner_goal_month
  ON public.goal_installments(user_id, goal_id, month_idx);

-- 2) RLS and least-privilege access.
ALTER TABLE public.goal_installments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.goal_installments FORCE ROW LEVEL SECURITY;
ALTER TABLE public.goal_deposit_reversals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.goal_deposit_reversals FORCE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS goal_installments_owner_read ON public.goal_installments;
CREATE POLICY goal_installments_owner_read
  ON public.goal_installments
  FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

-- The frontend may create an unpaid plan row only for the signed-in user's goal.
DROP POLICY IF EXISTS goal_installments_owner_insert ON public.goal_installments;
CREATE POLICY goal_installments_owner_insert
  ON public.goal_installments
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = (SELECT auth.uid())
    AND paid_at IS NULL
    AND paid_amount = 0
    AND deposit_id IS NULL
    AND EXISTS (
      SELECT 1
      FROM public.goals g
      WHERE g.id = goal_id
        AND g.user_id = (SELECT auth.uid())
    )
  );

-- The frontend may edit only planned_amount on an unpaid row.
DROP POLICY IF EXISTS goal_installments_owner_update ON public.goal_installments;
CREATE POLICY goal_installments_owner_update
  ON public.goal_installments
  FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid()) AND paid_at IS NULL)
  WITH CHECK (user_id = (SELECT auth.uid()) AND paid_at IS NULL);

DROP POLICY IF EXISTS goal_deposit_reversals_owner_read ON public.goal_deposit_reversals;
CREATE POLICY goal_deposit_reversals_owner_read
  ON public.goal_deposit_reversals
  FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

REVOKE ALL ON public.goal_installments FROM anon, authenticated;
GRANT SELECT ON public.goal_installments TO authenticated;
GRANT INSERT (goal_id, month_idx, planned_amount, paid_amount, paid_at, deposit_id)
  ON public.goal_installments TO authenticated;
GRANT UPDATE (planned_amount)
  ON public.goal_installments TO authenticated;

REVOKE ALL ON public.goal_deposit_reversals FROM anon, authenticated;
GRANT SELECT ON public.goal_deposit_reversals TO authenticated;

-- 3) Recalculate unpaid monthly amounts without changing paid history.
CREATE OR REPLACE FUNCTION public.fn_refresh_goal_installments(p_goal_id bigint)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_goal public.goals%ROWTYPE;
  v_balance numeric(14,2);
  v_open integer;
  v_base numeric(14,2);
  v_last numeric(14,2);
  v_manual_total numeric(14,2);
BEGIN
  SELECT *
    INTO v_goal
  FROM public.goals
  WHERE id = p_goal_id
    AND user_id = (SELECT auth.uid())
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Goal not found' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.goal_installments (goal_id, user_id, month_idx)
  SELECT
    v_goal.id,
    v_goal.user_id,
    v_goal.start_month_idx + s.n
  FROM generate_series(0, v_goal.months - 1) AS s(n)
  ON CONFLICT (goal_id, month_idx) DO NOTHING;

  -- Remove only unpaid rows outside the edited plan. Paid rows remain as history.
  DELETE FROM public.goal_installments
  WHERE goal_id = v_goal.id
    AND user_id = v_goal.user_id
    AND paid_at IS NULL
    AND (
      month_idx < v_goal.start_month_idx
      OR month_idx >= v_goal.start_month_idx + v_goal.months
    );

  SELECT GREATEST(
    0,
    v_goal.target
      - v_goal.initial_amount
      - COALESCE(SUM(d.amount), 0)
  )
  INTO v_balance
  FROM public.goal_deposits d
  WHERE d.goal_id = v_goal.id
    AND d.user_id = v_goal.user_id;

  v_balance := COALESCE(
    v_balance,
    GREATEST(0, v_goal.target - v_goal.initial_amount)
  );

  -- Keep manually edited unpaid months fixed; distribute only the remainder
  -- across automatically managed unpaid months.
  SELECT COALESCE(SUM(planned_amount), 0)
  INTO v_manual_total
  FROM public.goal_installments
  WHERE goal_id = v_goal.id
    AND user_id = v_goal.user_id
    AND paid_at IS NULL
    AND is_manual = true;

  v_balance := GREATEST(0, v_balance - v_manual_total);

  SELECT COUNT(*)
  INTO v_open
  FROM public.goal_installments
  WHERE goal_id = v_goal.id
    AND user_id = v_goal.user_id
    AND paid_at IS NULL
    AND is_manual = false;

  IF v_open <= 0 THEN
    RETURN;
  END IF;

  v_base := floor((v_balance / v_open) * 100) / 100;
  v_last := v_balance - (v_base * (v_open - 1));

  WITH ordered AS (
    SELECT
      id,
      row_number() OVER (ORDER BY month_idx) AS rn,
      count(*) OVER () AS total
    FROM public.goal_installments
    WHERE goal_id = v_goal.id
      AND user_id = v_goal.user_id
      AND paid_at IS NULL
      AND is_manual = false
  )
  UPDATE public.goal_installments gi
  SET
    planned_amount = CASE
      WHEN ordered.rn = ordered.total THEN v_last
      ELSE v_base
    END,
    is_manual = false
  FROM ordered
  WHERE gi.id = ordered.id;
END;
$$;

-- Mark direct authenticated-client edits as manual overrides.
-- SECURITY DEFINER recalculations run as the function owner and do not trip this rule.
CREATE OR REPLACE FUNCTION public.fn_mark_manual_goal_installment()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF current_user = 'authenticated'
     AND NEW.planned_amount IS DISTINCT FROM OLD.planned_amount THEN
    NEW.is_manual := true;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS goal_installment_manual_override ON public.goal_installments;
CREATE TRIGGER goal_installment_manual_override
BEFORE UPDATE OF planned_amount ON public.goal_installments
FOR EACH ROW
EXECUTE FUNCTION public.fn_mark_manual_goal_installment();

CREATE OR REPLACE FUNCTION public.fn_mark_manual_goal_installment_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF current_user = 'authenticated' AND NEW.planned_amount > 0 THEN
    NEW.is_manual := true;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS goal_installment_manual_insert ON public.goal_installments;
CREATE TRIGGER goal_installment_manual_insert
BEFORE INSERT ON public.goal_installments
FOR EACH ROW
EXECUTE FUNCTION public.fn_mark_manual_goal_installment_insert();

-- 4) Backfill existing goals and unambiguous historical deposits.
-- Use the original deposit timestamp, not the migration execution time.
DO $$
DECLARE
  g record;
BEGIN
  FOR g IN
    SELECT id, user_id, start_month_idx, months
    FROM public.goals
  LOOP
    INSERT INTO public.goal_installments (goal_id, user_id, month_idx)
    SELECT
      g.id,
      g.user_id,
      g.start_month_idx + s.n
    FROM generate_series(0, g.months - 1) AS s(n)
    ON CONFLICT (goal_id, month_idx) DO NOTHING;

    -- Link a month only when exactly one historical deposit exists in that month.
    -- Multiple deposits are deliberately left untouched and unchecked.
    UPDATE public.goal_installments gi
    SET
      paid_amount = x.amount,
      paid_at = x.created_at,
      deposit_id = x.deposit_id
    FROM (
      SELECT
        d.goal_id,
        d.month_idx,
        MIN(d.amount) AS amount,
        MIN(d.id) AS deposit_id,
        MIN(d.created_at) AS created_at
      FROM public.goal_deposits d
      WHERE d.goal_id = g.id
        AND d.user_id = g.user_id
      GROUP BY d.goal_id, d.month_idx
      HAVING COUNT(*) = 1
    ) x
    WHERE gi.goal_id = g.id
      AND gi.user_id = g.user_id
      AND gi.month_idx = x.month_idx
      AND gi.paid_at IS NULL
      AND gi.deposit_id IS NULL;

    UPDATE public.goal_deposits d
    SET installment_id = gi.id
    FROM public.goal_installments gi
    WHERE gi.goal_id = g.id
      AND gi.user_id = g.user_id
      AND gi.month_idx = d.month_idx
      AND gi.deposit_id = d.id
      AND d.goal_id = g.id
      AND d.user_id = g.user_id
      AND d.installment_id IS NULL;
  END LOOP;
END
$$;

-- Initialize planned amounts for every existing goal after historical deposits
-- have been linked. Preserve paid rows and any manual overrides.
WITH remaining AS (
  SELECT
    g.id AS goal_id,
    g.user_id,
    GREATEST(
      0,
      g.target - g.initial_amount - COALESCE(SUM(d.amount), 0)
    ) AS balance
  FROM public.goals g
  LEFT JOIN public.goal_deposits d
    ON d.goal_id = g.id
   AND d.user_id = g.user_id
  GROUP BY g.id, g.user_id, g.target, g.initial_amount
),
open_rows AS (
  SELECT
    gi.id,
    r.balance,
    row_number() OVER (PARTITION BY gi.goal_id ORDER BY gi.month_idx) AS rn,
    count(*) OVER (PARTITION BY gi.goal_id) AS total
  FROM public.goal_installments gi
  JOIN remaining r
    ON r.goal_id = gi.goal_id
   AND r.user_id = gi.user_id
  WHERE gi.paid_at IS NULL
    AND gi.is_manual = false
),
allocated AS (
  SELECT
    id,
    CASE
      WHEN rn = total THEN
        balance - (
          floor((balance / total) * 100) / 100
        ) * (total - 1)
      ELSE floor((balance / total) * 100) / 100
    END AS planned_amount
  FROM open_rows
)
UPDATE public.goal_installments gi
SET planned_amount = allocated.planned_amount
FROM allocated
WHERE gi.id = allocated.id;

-- 5) Pay one monthly installment atomically.
CREATE OR REPLACE FUNCTION public.fn_pay_goal_installment(
  p_goal_id bigint,
  p_month_idx integer,
  p_amount numeric
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_goal public.goals%ROWTYPE;
  v_row public.goal_installments%ROWTYPE;
  v_deposit_id bigint;
  v_balance numeric(14,2);
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
  END IF;

  IF p_amount IS NULL
     OR p_amount <= 0
     OR p_amount > 999999999999.99
     OR p_amount <> round(p_amount, 2) THEN
    RAISE EXCEPTION 'Invalid deposit amount' USING ERRCODE = '22023';
  END IF;

  SELECT *
  INTO v_goal
  FROM public.goals
  WHERE id = p_goal_id
    AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Goal not found' USING ERRCODE = 'P0002';
  END IF;

  IF p_month_idx < v_goal.start_month_idx
     OR p_month_idx >= v_goal.start_month_idx + v_goal.months THEN
    RAISE EXCEPTION 'Month is outside the goal plan' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.goal_installments (goal_id, user_id, month_idx)
  VALUES (p_goal_id, v_uid, p_month_idx)
  ON CONFLICT (goal_id, month_idx) DO NOTHING;

  SELECT *
  INTO v_row
  FROM public.goal_installments
  WHERE goal_id = p_goal_id
    AND user_id = v_uid
    AND month_idx = p_month_idx
  FOR UPDATE;

  IF v_row.paid_at IS NOT NULL THEN
    RAISE EXCEPTION 'Installment already paid' USING ERRCODE = '23505';
  END IF;

  INSERT INTO public.goal_deposits (
    goal_id, user_id, amount, month_idx, installment_id
  )
  VALUES (
    p_goal_id, v_uid, p_amount, p_month_idx, v_row.id
  )
  RETURNING id INTO v_deposit_id;

  UPDATE public.goal_installments
  SET
    paid_amount = p_amount,
    paid_at = now(),
    deposit_id = v_deposit_id
  WHERE id = v_row.id
    AND user_id = v_uid;

  -- Recalculate after marking this month paid, so only the remaining months share
  -- the remaining balance.
  PERFORM public.fn_refresh_goal_installments(p_goal_id);

  SELECT
    v_goal.initial_amount + COALESCE(SUM(amount), 0)
  INTO v_balance
  FROM public.goal_deposits
  WHERE goal_id = p_goal_id
    AND user_id = v_uid;

  RETURN COALESCE(v_balance, v_goal.initial_amount);
END;
$$;

-- 6) Unpay by archiving the original deposit before removing it from the active balance.
CREATE OR REPLACE FUNCTION public.fn_unpay_goal_installment(
  p_goal_id bigint,
  p_month_idx integer
)
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_goal public.goals%ROWTYPE;
  v_row public.goal_installments%ROWTYPE;
  v_balance numeric(14,2);
  v_archived integer;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '28000';
  END IF;

  SELECT *
  INTO v_goal
  FROM public.goals
  WHERE id = p_goal_id
    AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Goal not found' USING ERRCODE = 'P0002';
  END IF;

  SELECT *
  INTO v_row
  FROM public.goal_installments
  WHERE goal_id = p_goal_id
    AND user_id = v_uid
    AND month_idx = p_month_idx
  FOR UPDATE;

  IF NOT FOUND OR v_row.paid_at IS NULL OR v_row.deposit_id IS NULL THEN
    RAISE EXCEPTION 'Paid installment not found' USING ERRCODE = 'P0002';
  END IF;

  INSERT INTO public.goal_deposit_reversals (
    original_deposit_id,
    goal_id,
    user_id,
    amount,
    month_idx,
    original_created_at,
    reversed_at
  )
  SELECT
    d.id,
    d.goal_id,
    d.user_id,
    d.amount,
    d.month_idx,
    d.created_at,
    now()
  FROM public.goal_deposits d
  WHERE d.id = v_row.deposit_id
    AND d.goal_id = p_goal_id
    AND d.user_id = v_uid
  ON CONFLICT (original_deposit_id) DO NOTHING;

  GET DIAGNOSTICS v_archived = ROW_COUNT;

  IF v_archived = 0 AND NOT EXISTS (
    SELECT 1
    FROM public.goal_deposit_reversals r
    WHERE r.original_deposit_id = v_row.deposit_id
      AND r.goal_id = p_goal_id
      AND r.user_id = v_uid
  ) THEN
    RAISE EXCEPTION 'Original deposit could not be archived' USING ERRCODE = 'P0002';
  END IF;

  DELETE FROM public.goal_deposits
  WHERE id = v_row.deposit_id
    AND goal_id = p_goal_id
    AND user_id = v_uid;

  UPDATE public.goal_installments
  SET
    paid_amount = 0,
    paid_at = NULL,
    deposit_id = NULL
  WHERE id = v_row.id
    AND user_id = v_uid;

  PERFORM public.fn_refresh_goal_installments(p_goal_id);

  SELECT
    v_goal.initial_amount + COALESCE(SUM(amount), 0)
  INTO v_balance
  FROM public.goal_deposits
  WHERE goal_id = p_goal_id
    AND user_id = v_uid;

  RETURN COALESCE(v_balance, v_goal.initial_amount);
END;
$$;

-- 7) Refresh schedules after deposits are added or removed.
CREATE OR REPLACE FUNCTION public.fn_goal_deposit_refresh_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    PERFORM public.fn_refresh_goal_installments(OLD.goal_id);
    RETURN OLD;
  ELSE
    PERFORM public.fn_refresh_goal_installments(NEW.goal_id);
    RETURN NEW;
  END IF;
END;
$$;

DROP TRIGGER IF EXISTS goal_deposit_refresh ON public.goal_deposits;
CREATE TRIGGER goal_deposit_refresh
AFTER INSERT OR DELETE ON public.goal_deposits
FOR EACH ROW
EXECUTE FUNCTION public.fn_goal_deposit_refresh_trigger();

-- Refresh schedules after goal duration, start month, or target changes.
CREATE OR REPLACE FUNCTION public.fn_goal_plan_update_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.months IS DISTINCT FROM OLD.months
     OR NEW.start_month_idx IS DISTINCT FROM OLD.start_month_idx
     OR NEW.target IS DISTINCT FROM OLD.target THEN
    PERFORM public.fn_refresh_goal_installments(NEW.id);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS goal_plan_update ON public.goals;
CREATE TRIGGER goal_plan_update
AFTER UPDATE OF months, start_month_idx, target ON public.goals
FOR EACH ROW
EXECUTE FUNCTION public.fn_goal_plan_update_trigger();

-- New goals receive their monthly rows and an initial evenly split plan.
CREATE OR REPLACE FUNCTION public.fn_goal_plan_insert_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM public.fn_refresh_goal_installments(NEW.id);
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS goal_plan_insert ON public.goals;
CREATE TRIGGER goal_plan_insert
AFTER INSERT ON public.goals
FOR EACH ROW
EXECUTE FUNCTION public.fn_goal_plan_insert_trigger();

-- 8) Function permissions.
REVOKE ALL ON FUNCTION public.fn_refresh_goal_installments(bigint)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_mark_manual_goal_installment()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_mark_manual_goal_installment_insert()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_pay_goal_installment(bigint, integer, numeric)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.fn_unpay_goal_installment(bigint, integer)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.fn_pay_goal_installment(bigint, integer, numeric)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.fn_unpay_goal_installment(bigint, integer)
  TO authenticated;

-- Existing goal edits already have column-level grants from the prior migration.
-- Add only the start-month column required by the current frontend.
GRANT UPDATE (start_month_idx) ON public.goals TO authenticated;

COMMIT;
