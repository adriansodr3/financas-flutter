-- History-preserving finance operations. No historical rows are updated by the migration.
alter table public.fixed_expenses add column if not exists due_day integer;
alter table public.fixed_expenses add column if not exists valid_until date;
alter table public.transactions add column if not exists fixed_occurrence_month date;
alter table public.installments add column if not exists closed_at date;

-- Existing rows intentionally keep NULL occurrence keys: no unsafe historical backfill.
create unique index if not exists transactions_fixed_occurrence_once
  on public.transactions (user_id, fixed_expense_id, fixed_occurrence_month)
  where is_fixed and fixed_expense_id is not null and fixed_occurrence_month is not null;

create or replace function public.finops_schedule_date(p_start date, p_offset integer)
returns date language sql immutable strict security invoker set search_path = '' as $$
  select month_start + least(
    extract(day from p_start)::integer,
    extract(day from (month_start + interval '1 month - 1 day'))::integer
  ) - 1
  from (select (date_trunc('month', p_start::timestamp) + make_interval(months => p_offset))::date as month_start) q;
$$;

create or replace function public.finops_materialize_fixed(p_month date)
returns void language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_month date := date_trunc('month', p_month::timestamp)::date;
  v_next date := (v_month + interval '1 month')::date;
begin
  if v_uid is null or p_month is null then raise exception 'Sessão ou mês inválido'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  insert into public.transactions
    (user_id, category_id, type, amount, description, date, is_fixed, fixed_expense_id, fixed_occurrence_month)
  select v_uid, f.category_id, f.type, f.amount, f.description,
         v_month + least(greatest(coalesce(f.due_day, 1), 1), extract(day from v_next - 1)::integer) - 1,
         true, f.id, v_month
  from public.fixed_expenses f
  where f.user_id = v_uid
    and (f.active or f.valid_until is not null)
    and date_trunc('month', f.valid_from::timestamp)::date <= v_month
    and (f.valid_until is null or v_month < f.valid_until)
    and not exists (
      select from public.fixed_skipped s where s.user_id = v_uid and s.fixed_expense_id = f.id
        and s.month = to_char(v_month, 'YYYY-MM'))
    and not exists (
      select from public.transactions t where t.user_id = v_uid and t.fixed_expense_id = f.id and t.is_fixed
        and (t.fixed_occurrence_month = v_month or
             (t.fixed_occurrence_month is null and t.date >= v_month and t.date < v_next)))
  on conflict (user_id, fixed_expense_id, fixed_occurrence_month)
    where is_fixed and fixed_expense_id is not null and fixed_occurrence_month is not null do nothing;
end;
$$;

create or replace function public.finops_create_fixed(
  p_type text, p_amount numeric, p_description text, p_category uuid, p_valid_from date, p_due_day integer
) returns void language plpgsql security invoker set search_path = '' as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or p_valid_from is null or
     not coalesce(p_type in ('income','expense'), false) or
     coalesce(length(trim(p_description)),0) = 0 or
     not coalesce(round(p_amount,2) > 0 and p_amount < 10000000000,false) or
     (p_due_day is not null and p_due_day not between 1 and 31) then
    raise exception 'Dados do lançamento fixo inválidos';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  if p_category is not null and not exists (
    select from public.categories where id = p_category and user_id = v_uid and type = p_type
  ) then raise exception 'Categoria incompatível com o lançamento'; end if;
  insert into public.fixed_expenses (user_id, category_id, type, amount, description, valid_from, due_day)
    values (v_uid,p_category,p_type,round(p_amount,2),trim(p_description),date_trunc('month',p_valid_from::timestamp)::date,p_due_day);
end;
$$;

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
      and (t.date < v_effective or
        (t.fixed_occurrence_month is not null and date_trunc('month',t.date::timestamp)::date <> t.fixed_occurrence_month))
    on conflict (user_id, fixed_expense_id, month) do nothing;
  end if;

  update public.fixed_expenses set active = false, valid_until = v_month
    where id = p_id and user_id = v_uid;

  -- Ordinary generated occurrences are rebuilt; preserve any date shifted across months.
  delete from public.transactions t
    where t.user_id = v_uid and t.fixed_expense_id = p_id and t.is_fixed and t.date >= v_effective
      and (t.fixed_occurrence_month is null or t.fixed_occurrence_month = date_trunc('month',t.date::timestamp)::date);
end;
$$;

create or replace function public.finops_fixed_occurrence_action(
  p_id uuid, p_fixed_id uuid, p_action text, p_expected_date date,
  p_date date, p_amount numeric, p_description text, p_category uuid
) returns void language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_tx public.transactions%rowtype;
  v_month date;
begin
  if v_uid is null then raise exception 'Sessão inválida'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  select * into strict v_tx from public.transactions
    where id = p_id and user_id = v_uid and fixed_expense_id = p_fixed_id and is_fixed for update;
  if p_expected_date is not null and p_expected_date <> v_tx.date then
    raise exception 'Lançamento mudou; atualize e tente novamente';
  end if;
  v_month := coalesce(v_tx.fixed_occurrence_month, date_trunc('month', v_tx.date::timestamp)::date);

  insert into public.fixed_skipped (user_id, fixed_expense_id, month)
    values (v_uid, p_fixed_id, to_char(v_month, 'YYYY-MM'))
    on conflict (user_id, fixed_expense_id, month) do nothing;

  if p_action = 'delete' then
    delete from public.transactions where id = p_id and user_id = v_uid;
  elsif p_action = 'advance' and p_date is not null and p_date < v_tx.date then
    update public.transactions set date = p_date, fixed_occurrence_month = v_month
    where id = p_id and user_id = v_uid;
  elsif p_action = 'edit' and p_date is not null and
      coalesce(round(p_amount,2) > 0 and p_amount < 10000000000, false) then
    if p_category is not null and p_category is distinct from v_tx.category_id and not exists (
      select from public.categories c where c.id = p_category and c.user_id = v_uid and c.type = v_tx.type
    ) then raise exception 'Categoria incompatível com o lançamento'; end if;
    update public.transactions
      set date = p_date, amount = p_amount, description = coalesce(trim(p_description), ''),
        category_id = p_category, is_fixed = false, fixed_expense_id = null, fixed_occurrence_month = null
      where id = p_id and user_id = v_uid;
  else
    raise exception 'Ação ou dados inválidos';
  end if;
end;
$$;

create or replace function public.finops_create_installment(
  p_description text, p_amount numeric, p_count integer, p_start date, p_category uuid
) returns void language plpgsql security invoker set search_path = '' as $$
declare
  v_uid uuid := auth.uid();
  v_id uuid;
begin
  if v_uid is null or coalesce(length(trim(p_description)), 0) = 0 or p_start is null or
     not coalesce(p_count between 1 and 120, false) or
     not coalesce(round(p_amount,2) > 0 and round(p_amount,2) * p_count < 10000000000, false) then
    raise exception 'Dados do parcelamento inválidos';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  if p_category is not null and not exists (
    select from public.categories c where c.id = p_category and c.user_id = v_uid and c.type = 'expense'
  ) then raise exception 'Categoria incompatível com a despesa'; end if;
  insert into public.installments
    (user_id, category_id, description, total_amount, installment_amount, total_parcelas, start_date)
    values (v_uid, p_category, trim(p_description), round(p_amount, 2)*p_count, round(p_amount, 2), p_count, p_start)
    returning id into v_id;
  insert into public.transactions (user_id, category_id, type, amount, description, date, installment_id, installment_number)
    select v_uid, p_category, 'expense', round(p_amount, 2), format('%s (%s/%s)', trim(p_description), n, p_count),
           public.finops_schedule_date(p_start, n-1), v_id, n
    from generate_series(1,p_count) n;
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
    and t.date >= v_now and t.date = public.finops_schedule_date(v_plan.start_date,t.installment_number-1);

  update public.transactions t set
    category_id = p_category, amount = round(p_amount, 2),
    description = format('%s (%s/%s)', trim(p_description), t.installment_number, p_count),
    date = public.finops_schedule_date(p_start,t.installment_number-1)
  where t.user_id = v_uid and t.installment_id = p_id and t.installment_number <= p_count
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
    where user_id = v_uid and installment_id = p_id and date >= greatest(p_on,v_today);
  if p_mode = 'settle' then
    if v_total <= 0 or p_expected is null or v_total <> p_expected then
      raise exception 'O valor pendente mudou; atualize e confirme novamente';
    end if;
    insert into public.transactions (user_id, category_id, type, amount, description, date)
      values (v_uid, v_plan.category_id, 'expense', v_total, 'Quitação: ' || v_plan.description, greatest(p_on,v_today));
  end if;

  delete from public.transactions where user_id = v_uid and installment_id = p_id and date >= greatest(p_on,v_today);
  update public.installments set closed_at = greatest(p_on,v_today) where id = p_id and user_id = v_uid;
  return v_total;
end;
$$;

revoke execute on function public.finops_materialize_fixed(date) from public, anon;
revoke execute on function public.finops_change_fixed(uuid,date,boolean,text,numeric,uuid,integer) from public, anon;
revoke execute on function public.finops_fixed_occurrence_action(uuid,uuid,text,date,date,numeric,text,uuid) from public, anon;
revoke execute on function public.finops_create_installment(text,numeric,integer,date,uuid) from public, anon;
revoke execute on function public.finops_modify_installment(uuid,text,numeric,integer,date,uuid,date) from public, anon;
revoke execute on function public.finops_close_installment(uuid,text,date,numeric) from public, anon;
grant execute on function public.finops_materialize_fixed(date) to authenticated;
grant execute on function public.finops_change_fixed(uuid,date,boolean,text,numeric,uuid,integer) to authenticated;
grant execute on function public.finops_fixed_occurrence_action(uuid,uuid,text,date,date,numeric,text,uuid) to authenticated;
grant execute on function public.finops_create_installment(text,numeric,integer,date,uuid) to authenticated;
grant execute on function public.finops_modify_installment(uuid,text,numeric,integer,date,uuid,date) to authenticated;
grant execute on function public.finops_close_installment(uuid,text,date,numeric) to authenticated;

revoke execute on function public.finops_create_fixed(text,numeric,text,uuid,date,integer) from public, anon;
grant execute on function public.finops_create_fixed(text,numeric,text,uuid,date,integer) to authenticated;
