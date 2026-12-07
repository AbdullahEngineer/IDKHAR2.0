-- MASAR C.1: additive bank import staging; no existing tables modified.
BEGIN;
CREATE TABLE public.bank_message_imports (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 user_id uuid NOT NULL DEFAULT auth.uid() REFERENCES auth.users(id) ON DELETE CASCADE,
 fingerprint text NOT NULL CHECK (fingerprint ~ '^[0-9a-f]{64}$'),
 bank_name text CHECK (char_length(bank_name) <= 100),
 direction text NOT NULL CHECK (direction IN ('income','expense')),
 amount numeric(18,2) NOT NULL CHECK (amount > 0),
 currency text NOT NULL DEFAULT 'ر.س' CHECK (currency = 'ر.س'),
 merchant text CHECK (char_length(merchant) <= 200),
 category text NOT NULL DEFAULT 'أخرى' CHECK (category IN ('سكن','بنزين','فواتير','تسوق','ترفيه','التزامات','أخرى')),
 occurred_at timestamptz,
 account_last4 text CHECK (account_last4 ~ '^[0-9]{4}$'),
 created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(user_id,fingerprint)
);
ALTER TABLE public.bank_message_imports ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.bank_message_imports FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, DELETE ON public.bank_message_imports TO authenticated;
CREATE POLICY bank_import_select_own ON public.bank_message_imports FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()));
CREATE POLICY bank_import_insert_own ON public.bank_message_imports FOR INSERT TO authenticated WITH CHECK (user_id = (SELECT auth.uid()));
CREATE POLICY bank_import_delete_own ON public.bank_message_imports FOR DELETE TO authenticated USING (user_id = (SELECT auth.uid()));
CREATE INDEX idx_bank_import_user_created ON public.bank_message_imports(user_id,created_at DESC);
COMMIT;
