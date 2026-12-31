-- Editar um fixo criava uma nova versão sem copiar o cartão, e estender um
-- parcelamento criava parcelas sem cartão. Ambos passam a preservar o vínculo.
-- p_set_card = false (padrão, usado por clientes antigos) mantém o cartão atual;
-- p_set_card = true grava p_credit_card, inclusive NULL para remover.

DROP FUNCTION IF EXISTS public.finops_change_fixed(uuid, date, boolean, text, numeric, uuid, integer);

CREATE FUNCTION public.finops_change_fixed(
  p_id uuid, p_from_month date, p_deactivate boolean, p_description text,
  p_amount numeric, p_category uuid, p_due_day integer,
  p_credit_card uuid DEFAULT NULL, p_set_card boolean DEFAULT false
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $function$
declare
  v_uid uuid := auth.uid();
  v_month date := date_trunc('month', p_from_month::timestamp)::date;
  v_fixed public.fixed_expenses%rowtype;
  v_new uuid;
  v_card uuid;
  v_effective date := greatest(v_month, (now() at time zone 'America/Sao_Paulo')::date);
begin
  if v_uid is null or p_from_month is null then raise exception 'Sessão ou mês inválido'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  select * into strict v_fixed from public.fixed_expenses
    where id = p_id and user_id = v_uid and active for update;
  if not p_deactivate then
    if coalesce(length(trim(p_description)), 0) = 0 or
       not coalesce(round(p_amount,2) > 0 and p_amount < 10000000000, false) or
       (p_due_day is not null and p_due_day not between 1 and 31) then
      raise exception 'Dados do lançamento fixo inválidos';
    end if;
    if p_category is not null and p_category is distinct from v_fixed.category_id and not exists (
      select from public.categories c where c.id = p_category and c.user_id = v_uid and c.type = v_fixed.type
    ) then raise exception 'Categoria incompatível com o lançamento'; end if;

    v_card := case when coalesce(p_set_card, false) then p_credit_card else v_fixed.credit_card_id end;
    if v_card is not null and v_card is distinct from v_fixed.credit_card_id and not exists (
      select from public.credit_cards c where c.id = v_card and c.user_id = v_uid
    ) then raise exception 'Cartão de crédito inválido'; end if;

    insert into public.fixed_expenses
        (user_id, category_id, type, amount, description, valid_from, due_day, credit_card_id)
      values (v_uid, p_category, v_fixed.type, p_amount, trim(p_description),
        greatest(v_month, v_fixed.valid_from), p_due_day, v_card)
      returning id into v_new;

    -- Preserve overridden/skipped future occurrences when superseding a plan.
    insert into public.fixed_skipped (user_id, fixed_expense_id, month)
    select v_uid, v_new, s.month
      from public.fixed_skipped s
      where s.user_id = v_uid and s.fixed_expense_id = p_id and s.month >= to_char(v_month, 'YYYY-MM')
    on conflict (user_id, fixed_expense_id, month) do nothing;

    -- Never duplicate an earlier posted item or an occurrence moved to another month.
    insert into public.fixed_skipped (user_id, fixed_expense_id, month)
    select distinct v_uid, v_new,
      to_char(coalesce(t.fixed_occurrence_month, date_trunc('month',t.date::timestamp)::date), 'YYYY-MM')
    from public.transactions t
    where t.user_id = v_uid and t.fixed_expense_id = p_id and t.is_fixed
      and coalesce(t.fixed_occurrence_month, date_trunc('month',t.date::timestamp)::date) >= v_month
      and (t.is_paid is true or t.date < v_effective or
        (t.fixed_occurrence_month is not null and date_trunc('month',t.date::timestamp)::date <> t.fixed_occurrence_month))
    on conflict (user_id, fixed_expense_id, month) do nothing;
  end if;

  update public.fixed_expenses set active = false, valid_until = v_month
    where id = p_id and user_id = v_uid;

  -- Ordinary generated occurrences are rebuilt; preserve any date shifted across months.
  delete from public.transactions t
    where t.user_id = v_uid and t.fixed_expense_id = p_id and t.is_fixed and t.date >= v_effective
      and t.is_paid is not true
      and (t.fixed_occurrence_month is null or t.fixed_occurrence_month = date_trunc('month',t.date::timestamp)::date);
end;
$function$;

REVOKE ALL ON FUNCTION public.finops_change_fixed(uuid, date, boolean, text, numeric, uuid, integer, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finops_change_fixed(uuid, date, boolean, text, numeric, uuid, integer, uuid, boolean) TO authenticated, service_role;

-- Parcelas acrescentadas herdam o cartão das que já existem. Altera só o INSERT
-- final da função; falha se o corpo instalado não for o esperado.
DO $do$
DECLARE
  v_def text := pg_get_functiondef('public.finops_modify_installment(uuid,text,numeric,integer,date,uuid,date)'::regprocedure);
  v_new text;
BEGIN
  v_new := replace(v_def,
    'date, installment_id, installment_number)',
    'date, installment_id, installment_number, credit_card_id)');
  v_new := replace(v_new,
    'public.finops_schedule_date(p_start,n-1), p_id, n
',
    'public.finops_schedule_date(p_start,n-1), p_id, n,
           (select t.credit_card_id from public.transactions t
             where t.user_id = v_uid and t.installment_id = p_id and t.credit_card_id is not null
             order by t.installment_number desc limit 1)
');
  IF v_new NOT LIKE '%installment_number, credit_card_id)%' OR v_new NOT LIKE '%select t.credit_card_id%' THEN
    RAISE EXCEPTION 'finops_modify_installment inesperada; migração não aplicada';
  END IF;
  EXECUTE v_new;
END;
$do$;

NOTIFY pgrst, 'reload schema';
