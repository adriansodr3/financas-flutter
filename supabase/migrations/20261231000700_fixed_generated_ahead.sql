-- Os fixos só eram gravados quando alguém abria o mês, então saldo, relatórios
-- e cartões ignoravam meses não visitados. Agora ficam gerados 12 meses à
-- frente, e pedir um mês preenche todos os anteriores a ele.

CREATE FUNCTION public.finops_fixed_horizon() RETURNS date
LANGUAGE sql STABLE SET search_path = '' AS $function$
  SELECT (date_trunc('month', now() AT TIME ZONE 'America/Sao_Paulo') + interval '12 months')::date;
$function$;

-- SECURITY INVOKER: chamada pelo app, a RLS limita aos dados do próprio usuário.
CREATE FUNCTION public.finops_fill_fixed(p_uid uuid, p_through date) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $function$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_uid::text, 0));
  INSERT INTO public.transactions
    (user_id, category_id, type, amount, description, date,
     is_fixed, fixed_expense_id, fixed_occurrence_month, credit_card_id, is_paid)
  SELECT f.user_id, f.category_id, f.type, f.amount, f.description,
    m.month + LEAST(GREATEST(coalesce(f.due_day, 1), 1),
      EXTRACT(day FROM m.month + interval '1 month' - interval '1 day')::integer) - 1,
    true, f.id, m.month, f.credit_card_id,
    CASE WHEN f.type = 'expense' THEN false END
  FROM public.fixed_expenses f
  CROSS JOIN LATERAL (
    SELECT g::date AS month FROM generate_series(
      date_trunc('month', f.valid_from::timestamp),
      date_trunc('month', p_through::timestamp), interval '1 month') g
  ) m
  WHERE f.user_id = p_uid
    AND (f.active OR f.valid_until IS NOT NULL)
    AND (f.valid_until IS NULL OR m.month < f.valid_until)
    AND NOT EXISTS (
      SELECT FROM public.fixed_skipped s
      WHERE s.user_id = p_uid AND s.fixed_expense_id = f.id
        AND s.month = to_char(m.month, 'YYYY-MM'))
    AND NOT EXISTS (
      SELECT FROM public.transactions t
      WHERE t.user_id = p_uid AND t.fixed_expense_id = f.id AND t.is_fixed
        AND (t.fixed_occurrence_month = m.month OR
             (t.fixed_occurrence_month IS NULL AND t.date >= m.month
               AND t.date < (m.month + interval '1 month')::date)))
  ON CONFLICT (user_id, fixed_expense_id, fixed_occurrence_month)
    WHERE is_fixed AND fixed_expense_id IS NOT NULL AND fixed_occurrence_month IS NOT NULL
  DO NOTHING;
END;
$function$;

-- Mesma assinatura: o app já instalado passa a se beneficiar sem atualizar.
CREATE OR REPLACE FUNCTION public.finops_materialize_fixed(p_month date) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_horizon date := public.finops_fixed_horizon();
BEGIN
  IF v_uid IS NULL OR p_month IS NULL THEN RAISE EXCEPTION 'Sessão ou mês inválido'; END IF;
  PERFORM public.finops_fill_fixed(v_uid,
    LEAST(GREATEST(p_month, v_horizon), (v_horizon + interval '10 years')::date));
END;
$function$;

-- Saldo acumulado antes de uma data, somado no banco (a API devolve no máximo
-- 1000 linhas por consulta) e com os fixos do caminho já gerados.
CREATE FUNCTION public.finops_balance_before(p_date date) RETURNS numeric
LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $function$
BEGIN
  PERFORM public.finops_materialize_fixed(p_date);
  RETURN (SELECT coalesce(sum(CASE WHEN t.type = 'income' THEN t.amount ELSE -t.amount END), 0)
    FROM public.transactions t WHERE t.user_id = auth.uid() AND t.date < p_date);
END;
$function$;

REVOKE ALL ON FUNCTION public.finops_fixed_horizon() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.finops_fill_fixed(uuid, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.finops_balance_before(date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finops_fixed_horizon() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.finops_fill_fixed(uuid, date) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.finops_balance_before(date) TO authenticated, service_role;

-- Criar ou editar um fixo já gera os próximos meses na mesma operação.
DO $do$
DECLARE v_def text; v_new text; v_name text;
BEGIN
  FOREACH v_name IN ARRAY ARRAY[
    'public.finops_create_fixed(text,numeric,text,uuid,date,integer,uuid)',
    'public.finops_change_fixed(uuid,date,boolean,text,numeric,uuid,integer,uuid,boolean)'] LOOP
    v_def := pg_get_functiondef(v_name::regprocedure);
    v_new := regexp_replace(v_def, '\n(end;)\s*\$function\$\s*$',
      E'\n  PERFORM public.finops_fill_fixed(v_uid, public.finops_fixed_horizon());\n\\1\n$function$', 'i');
    IF v_new = v_def THEN RAISE EXCEPTION '% inesperada', v_name; END IF;
    EXECUTE v_new;
  END LOOP;
END;
$do$;

-- Todo dia 1º, às 3h de Brasília, avança o horizonte de todas as contas.
SELECT cron.schedule('gera-fixos', '0 6 1 * *', $cron$
  SELECT public.finops_fill_fixed(u.user_id, public.finops_fixed_horizon())
  FROM (SELECT DISTINCT user_id FROM public.fixed_expenses WHERE active) u;
$cron$);

-- Primeira carga: todas as contas já saem com os 12 meses.
SELECT public.finops_fill_fixed(u.user_id, public.finops_fixed_horizon())
FROM (SELECT DISTINCT user_id FROM public.fixed_expenses WHERE active) u;

NOTIFY pgrst, 'reload schema';
