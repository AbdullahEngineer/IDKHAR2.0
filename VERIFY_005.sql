-- Masar 2.0 — Verify goal planning and deposit-history support.
-- Run in Supabase SQL Editor. This is read-only.
SELECT
  EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='goals' AND column_name='plan_mode'
  ) AS goals_plan_mode_exists,
  EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='goals' AND column_name='monthly_amount'
  ) AS goals_monthly_amount_exists,
  EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='goal_deposits' AND column_name='created_at'
  ) AS deposits_created_at_exists,
  EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='goal_deposits' AND column_name='installment_id'
  ) AS deposits_installment_id_exists,
  to_regclass('public.goal_installments') IS NOT NULL AS goal_installments_table_exists,
  to_regprocedure('public.fn_update_goal_plan(bigint,text,numeric,integer,integer,text,numeric,boolean)') IS NOT NULL AS update_goal_plan_function_exists,
  to_regprocedure('public.fn_update_goal_deposit(bigint,numeric)') IS NOT NULL AS update_goal_deposit_function_exists,
  to_regprocedure('public.fn_delete_goal_deposit(bigint)') IS NOT NULL AS delete_goal_deposit_function_exists,
  to_regprocedure('public.fn_pay_goal_installment(bigint,integer,numeric)') IS NOT NULL AS pay_goal_installment_function_exists,
  to_regprocedure('public.fn_unpay_goal_installment(bigint,integer)') IS NOT NULL AS unpay_goal_installment_function_exists;
