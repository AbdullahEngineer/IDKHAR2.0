-- MASAR C.7.1: allow owners to edit their own imported bank transactions.
-- Additive migration: does not modify or delete existing rows.
BEGIN;

GRANT UPDATE ON TABLE public.bank_message_imports TO authenticated;

DROP POLICY IF EXISTS bank_import_update_own ON public.bank_message_imports;
CREATE POLICY bank_import_update_own
ON public.bank_message_imports
FOR UPDATE
TO authenticated
USING (user_id = (SELECT auth.uid()))
WITH CHECK (user_id = (SELECT auth.uid()));

COMMIT;
