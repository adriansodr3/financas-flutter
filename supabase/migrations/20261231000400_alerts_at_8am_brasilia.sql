-- O agendador usa UTC: 11h UTC = 8h em Brasília.
SELECT cron.alter_job(
  job_id := (SELECT jobid FROM cron.job WHERE jobname = 'alertas-vencimento-diario'),
  schedule := '0 11 * * *'
);
