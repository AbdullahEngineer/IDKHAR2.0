-- Masar 2.0 — 007: تفاصيل الأقساط الفردية وإمكانية تعديلها أو إلغائها
-- آمن لإعادة التنفيذ: لا يحذف أو يعيد كتابة أي بيانات موجودة.
BEGIN;

ALTER TABLE public.commitments
  ADD COLUMN IF NOT EXISTS installment_details jsonb NOT NULL DEFAULT '{}'::jsonb;

-- حماية شكل البيانات: تفاصيل كل قسط تحفظ ككائن JSONB مفهرس برقم الشهر.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'commitments_installment_details_object_check'
      AND conrelid = 'public.commitments'::regclass
  ) THEN
    ALTER TABLE public.commitments
      ADD CONSTRAINT commitments_installment_details_object_check
      CHECK (jsonb_typeof(installment_details) = 'object');
  END IF;
END $$;

GRANT SELECT, UPDATE ON public.commitments TO authenticated;

COMMIT;
