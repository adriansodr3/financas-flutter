-- Comprovantes de despesas. O app só lê; quem grava e apaga é a função
-- "receipts", depois de validar o conteúdo do arquivo.
CREATE TABLE public.receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  transaction_id uuid NOT NULL REFERENCES public.transactions(id) ON DELETE CASCADE,
  path text NOT NULL UNIQUE,
  file_name text NOT NULL CHECK (char_length(file_name) BETWEEN 1 AND 100),
  mime_type text NOT NULL CHECK (mime_type IN ('image/jpeg', 'image/png', 'application/pdf')),
  size_bytes integer NOT NULL CHECK (size_bytes BETWEEN 1 AND 5242880),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (path LIKE user_id::text || '/%')
);
CREATE INDEX receipts_transaction_id_idx ON public.receipts (transaction_id);
CREATE INDEX receipts_user_id_idx ON public.receipts (user_id);

ALTER TABLE public.receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.receipts FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.receipts TO authenticated;
GRANT SELECT, INSERT, DELETE ON public.receipts TO service_role;
CREATE POLICY receipts_select_own ON public.receipts
  FOR SELECT TO authenticated USING ((SELECT auth.uid()) = user_id);

-- Limites conferidos no banco, sob trava, para valer também em envios simultâneos.
CREATE FUNCTION public.finops_check_receipt() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $function$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(NEW.user_id::text, 0));
  IF NOT EXISTS (SELECT FROM public.transactions t
      WHERE t.id = NEW.transaction_id AND t.user_id = NEW.user_id AND t.type = 'expense') THEN
    RAISE EXCEPTION 'receipt_expense_not_found';
  END IF;
  IF (SELECT count(*) FROM public.receipts r WHERE r.transaction_id = NEW.transaction_id) >= 5 THEN
    RAISE EXCEPTION 'receipt_limit_per_expense';
  END IF;
  IF (SELECT coalesce(sum(r.size_bytes), 0) FROM public.receipts r WHERE r.user_id = NEW.user_id)
      + NEW.size_bytes > 209715200 THEN
    RAISE EXCEPTION 'receipt_storage_full';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.finops_check_receipt() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER finops_check_receipt BEFORE INSERT ON public.receipts
  FOR EACH ROW EXECUTE FUNCTION public.finops_check_receipt();

-- Bucket privado. Sem política de INSERT/UPDATE/DELETE, o app não grava direto.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('receipts', 'receipts', false, 5242880, ARRAY['image/jpeg', 'image/png', 'application/pdf'])
ON CONFLICT (id) DO UPDATE SET public = false,
  file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
CREATE POLICY receipts_read_own ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'receipts' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

-- Arquivos cujo lançamento (ou conta) foi excluído; a limpeza diária os apaga.
CREATE FUNCTION public.finops_orphan_receipts() RETURNS SETOF text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT o.name FROM storage.objects o
  WHERE o.bucket_id = 'receipts' AND o.created_at < now() - interval '1 hour'
    AND NOT EXISTS (SELECT FROM public.receipts r WHERE r.path = o.name)
  ORDER BY o.created_at LIMIT 500;
$function$;
REVOKE ALL ON FUNCTION public.finops_orphan_receipts() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finops_orphan_receipts() TO service_role;

-- Editar um fixo recria os lançamentos futuros em aberto, e desfazer a baixa de
-- um recebível apaga o lançamento. Quem tem comprovante passa a ser preservado.
DO $do$
DECLARE
  v_def text; v_new text;
  v_has constant text := 'exists (select from public.receipts r where r.transaction_id = t.id)';
BEGIN
  v_def := pg_get_functiondef('public.finops_change_fixed(uuid,date,boolean,text,numeric,uuid,integer,uuid,boolean)'::regprocedure);
  v_new := replace(v_def, 'and (t.is_paid is true or t.date < v_effective or',
    'and (t.is_paid is true or t.date < v_effective or ' || v_has || ' or');
  IF v_new = v_def THEN RAISE EXCEPTION 'finops_change_fixed inesperada (1)'; END IF;
  v_def := v_new;
  v_new := replace(v_def, E'      and t.is_paid is not true\n', E'      and t.is_paid is not true and not ' || v_has || E'\n');
  IF v_new = v_def THEN RAISE EXCEPTION 'finops_change_fixed inesperada (2)'; END IF;
  EXECUTE v_new;

  v_def := pg_get_functiondef('public.finops_unsettle_receivable(uuid)'::regprocedure);
  v_new := replace(v_def, 'IF v_tx.amount       != v_rec.amount',
    'IF EXISTS (SELECT FROM receipts r WHERE r.transaction_id = v_tx.id)
  OR v_tx.amount       != v_rec.amount');
  IF v_new = v_def THEN RAISE EXCEPTION 'finops_unsettle_receivable inesperada'; END IF;
  EXECUTE v_new;
END;
$do$;

-- Limpeza diária às 4h de Brasília, com o mesmo segredo do alerta.
SELECT cron.schedule('limpeza-comprovantes', '0 7 * * *', $cron$
  SELECT net.http_post(
    url := 'https://cogmxnspkpqycygqlvwu.supabase.co/functions/v1/receipts?purge=1',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (SELECT decrypted_secret FROM vault.decrypted_secrets
                        WHERE name = 'send_due_alerts_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000
  );
$cron$);

NOTIFY pgrst, 'reload schema';
