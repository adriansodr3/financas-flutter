-- NULL means a historical transaction has no recorded payment status.
alter table public.transactions add column if not exists is_paid boolean;

do $$
begin
  if not exists (select 1 from pg_constraint
    where conrelid = 'public.transactions'::regclass and conname = 'transactions_payment_only_expenses') then
    alter table public.transactions add constraint transactions_payment_only_expenses
      check (is_paid is null or type = 'expense') not valid;
  end if;
end;
$$;

create or replace function public.finops_default_expense_payment()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if new.type = 'expense' and new.is_paid is null then new.is_paid := false; end if;
  return new;
end;
$$;
drop trigger if exists finops_default_expense_payment on public.transactions;
create trigger finops_default_expense_payment before insert on public.transactions
for each row execute function public.finops_default_expense_payment();

create or replace function public.finops_set_expense_paid(p_id uuid, p_paid boolean)
returns void language plpgsql security invoker set search_path = '' as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or p_id is null or p_paid is null then raise exception 'Dados inválidos'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  update public.transactions set is_paid = p_paid
    where id = p_id and user_id = v_uid and type = 'expense';
  if not found then raise exception 'Despesa não encontrada'; end if;
end;
$$;
revoke execute on function public.finops_set_expense_paid(uuid,boolean) from public, anon;
grant execute on function public.finops_set_expense_paid(uuid,boolean) to authenticated;

-- Preserve confirmed payments when changing plans or settling a balance.
create or replace function public.finops_change_fixed(
  p_id uuid, p_from_month date, p_deactivate boolean, p_description text,
  p_amount numeric, p_category uuid, p_due_day integer
) returns void language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_month date := date_trunc('month', p_from_month::timestamp)::date;
  v_fixed public.fixed_expenses%rowtype;
  v_new uuid;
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

    insert into public.fixed_expenses (user_id, category_id, type, amount, description, valid_from, due_day)
      values (v_uid, p_category, v_fixed.type, p_amount, trim(p_description),
        greatest(v_month, v_fixed.valid_from), p_due_day)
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
$$;

create or replace function public.finops_modify_installment(
  p_id uuid, p_description text, p_amount numeric, p_count integer, p_start date,
  p_category uuid, p_from date
) returns void language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_plan public.installments%rowtype;
  v_now date := greatest(p_from, (now() at time zone 'America/Sao_Paulo')::date);
begin
  if v_uid is null or coalesce(length(trim(p_description)), 0) = 0 or p_start is null or p_from is null or
     not coalesce(p_count between 1 and 120, false) or
     not coalesce(round(p_amount,2) > 0 and round(p_amount,2) * p_count < 10000000000, false) then
    raise exception 'Dados do parcelamento inválidos';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  select * into strict v_plan from public.installments
    where id = p_id and user_id = v_uid and closed_at is null for update;
  perform 1 from public.transactions where user_id = v_uid and installment_id = p_id for update;
  if p_category is not null and p_category is distinct from v_plan.category_id and not exists (
    select from public.categories c where c.id = p_category and c.user_id = v_uid and c.type = 'expense'
  ) then raise exception 'Categoria incompatível com a despesa'; end if;

  if exists (
    select from public.transactions t
    where t.user_id = v_uid and t.installment_id = p_id and t.is_paid is true
      and (p_start <> v_plan.start_date or t.installment_number > p_count)
  ) then raise exception 'A data ou quantidade não pode alterar parcelas pagas'; end if;

  -- Schedule moves/shortening cannot rewrite a historical or manually moved transaction.
  if exists (
    select from public.transactions t
    where t.user_id = v_uid and t.installment_id = p_id and
      (t.date < v_now or t.installment_number is null or
       t.date <> public.finops_schedule_date(v_plan.start_date, t.installment_number-1)) and
      (p_start <> v_plan.start_date or t.installment_number > p_count)
  ) then raise exception 'A data ou quantidade não pode alterar parcelas passadas ou adiantadas'; end if;

  if p_start <> v_plan.start_date and
    exists (select from generate_series(1,p_count) n where public.finops_schedule_date(p_start,n-1) < v_now)
  then raise exception 'A nova agenda não pode criar parcelas no passado'; end if;

  if exists (select from generate_series(v_plan.total_parcelas+1,p_count) n
    where public.finops_schedule_date(p_start,n-1) < v_now)
  then raise exception 'A extensão do parcelamento não pode criar parcelas no passado'; end if;

  delete from public.transactions t
  where t.user_id = v_uid and t.installment_id = p_id and t.installment_number > p_count
    and t.is_paid is not true
    and t.date >= v_now and t.date = public.finops_schedule_date(v_plan.start_date,t.installment_number-1);

  update public.transactions t set
    category_id = p_category, amount = round(p_amount, 2),
    description = format('%s (%s/%s)', trim(p_description), t.installment_number, p_count),
    date = public.finops_schedule_date(p_start,t.installment_number-1)
  where t.user_id = v_uid and t.installment_id = p_id and t.installment_number <= p_count
    and t.is_paid is not true
    and t.date >= v_now and t.date = public.finops_schedule_date(v_plan.start_date,t.installment_number-1);

  -- Never recreate a missing old index (explicitly deleted/moved).
  insert into public.transactions (user_id, category_id, type, amount, description, date, installment_id, installment_number)
    select v_uid, p_category, 'expense', round(p_amount, 2), format('%s (%s/%s)', trim(p_description), n, p_count),
           public.finops_schedule_date(p_start,n-1), p_id, n
    from generate_series(v_plan.total_parcelas+1,p_count) n;

  update public.installments set
    description = trim(p_description), installment_amount = round(p_amount, 2),
    total_amount = coalesce((select sum(t.amount) from public.transactions t
      where t.user_id = v_uid and t.installment_id = p_id),0),
    total_parcelas = p_count, start_date = p_start, category_id = p_category
    where id = p_id and user_id = v_uid;
end;
$$;

create or replace function public.finops_close_installment(
  p_id uuid, p_mode text, p_on date, p_expected numeric
) returns numeric language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_plan public.installments%rowtype;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_total numeric;
begin
  if v_uid is null or p_on is null or abs(v_today-p_on) > 1 or not coalesce(p_mode in ('settle','cancel'),false) then
    raise exception 'Sessão ou data inválida';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  select * into strict v_plan from public.installments
    where id = p_id and user_id = v_uid and closed_at is null for update;
  perform 1 from public.transactions where user_id = v_uid and installment_id = p_id for update;

  select coalesce(sum(amount),0) into v_total from public.transactions
    where user_id = v_uid and installment_id = p_id
    and is_paid is not true and date >= greatest(p_on,v_today);
  if p_mode = 'settle' then
    if v_total <= 0 or p_expected is null or v_total <> p_expected then
      raise exception 'O valor pendente mudou; atualize e confirme novamente';
    end if;
    insert into public.transactions (user_id, category_id, type, amount, description, date, is_paid)
      values (v_uid, v_plan.category_id, 'expense', v_total, 'Quitação: ' || v_plan.description, greatest(p_on,v_today), true);
  end if;

  delete from public.transactions where user_id = v_uid and installment_id = p_id
    and is_paid is not true and date >= greatest(p_on,v_today);
  update public.installments set closed_at = greatest(p_on,v_today) where id = p_id and user_id = v_uid;
  return v_total;
end;
$$;
