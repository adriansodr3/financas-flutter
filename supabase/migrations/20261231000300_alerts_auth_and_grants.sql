-- 1. Funções com privilégio elevado deixam de aceitar chamadas sem login.
REVOKE ALL ON FUNCTION public.finops_settle_receivable(uuid, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.finops_unsettle_receivable(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finops_settle_receivable(uuid, date) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.finops_unsettle_receivable(uuid) TO authenticated, service_role;
-- Só o gatilho de cadastro usa esta; gatilhos não dependem de EXECUTE do usuário.
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

-- 2. Segredo do alerta diário, gerado aqui e guardado cifrado no Vault.
DO $do$
BEGIN
  IF NOT EXISTS (SELECT FROM vault.secrets WHERE name = 'send_due_alerts_secret') THEN
    PERFORM vault.create_secret(
      encode(extensions.gen_random_bytes(32), 'hex'),
      'send_due_alerts_secret', 'Autentica o agendamento do alerta de vencimento');
  END IF;
END;
$do$;

CREATE OR REPLACE FUNCTION public.finops_check_cron_secret(p_secret text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT EXISTS (
    SELECT FROM vault.decrypted_secrets s
    WHERE s.name = 'send_due_alerts_secret' AND s.decrypted_secret = p_secret
  );
$function$;
REVOKE ALL ON FUNCTION public.finops_check_cron_secret(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finops_check_cron_secret(text) TO service_role;

-- 3. O agendamento passa a enviar o segredo (mesmo nome = atualiza o existente).
SELECT cron.schedule('alertas-vencimento-diario', '0 8 * * *', $cron$
  SELECT net.http_post(
    url := 'https://cogmxnspkpqycygqlvwu.supabase.co/functions/v1/send-due-alerts',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-cron-secret', (SELECT decrypted_secret FROM vault.decrypted_secrets
                        WHERE name = 'send_due_alerts_secret')),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000
  );
$cron$);

NOTIFY pgrst, 'reload schema';
