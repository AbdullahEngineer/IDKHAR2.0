-- MASAR C.7: additive metadata for a unified bank activity feed.
-- Safe to run after 011_bank_import_foundation.sql. Does not delete or rewrite existing rows.
BEGIN;

ALTER TABLE public.bank_message_imports
  ADD COLUMN IF NOT EXISTS transaction_type text,
  ADD COLUMN IF NOT EXISTS payment_method text,
  ADD COLUMN IF NOT EXISTS counterparty text;

CREATE INDEX IF NOT EXISTS idx_bank_import_user_occurred
  ON public.bank_message_imports (user_id, occurred_at DESC)
  WHERE occurred_at IS NOT NULL;

COMMENT ON COLUMN public.bank_message_imports.transaction_type IS
  'Normalized transaction type, e.g. POS purchase, ATM withdrawal, incoming/outgoing transfer, deposit, refund.';
COMMENT ON COLUMN public.bank_message_imports.payment_method IS
  'Payment rail extracted from the bank message, e.g. mada, Visa, Apple Pay.';
COMMENT ON COLUMN public.bank_message_imports.counterparty IS
  'Counterparty for incoming/outgoing transfers when present in the message.';

COMMIT;

-- Verification (run separately after the migration):
-- SELECT column_name, data_type
-- FROM information_schema.columns
-- WHERE table_schema='public' AND table_name='bank_message_imports'
--   AND column_name IN ('transaction_type','payment_method','counterparty')
-- ORDER BY column_name;
