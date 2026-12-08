-- Cartão de crédito em gastos fixos e parcelamentos
-- Adiciona credit_card_id em fixed_expenses e propaga para transações materializadas/criadas.

-- ── 1. Coluna na tabela de fixos ─────────────────────────────
ALTER TABLE public.fixed_expenses
  ADD COLUMN IF NOT EXISTS credit_card_id uuid
    REFERENCES public.credit_cards(id) ON DELETE SET NULL;

-- ── 2. finops_create_fixed  (adiciona p_credit_card) ─────────
CREATE OR REPLACE FUNCTION public.finops_create_fixed(
  p_type text, p_amount numeric, p_description text,
  p_category uuid, p_valid_from date, p_due_day integer,
  p_credit_card uuid DEFAULT NULL
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL OR p_valid_from IS NULL OR
     NOT coalesce(p_type IN ('income','expense'), false) OR
     coalesce(length(trim(p_description)),0) = 0 OR
     NOT coalesce(round(p_amount,2) > 0 AND p_amount < 10000000000, false) OR
     (p_due_day IS NOT NULL AND p_due_day NOT BETWEEN 1 AND 31) THEN
    RAISE EXCEPTION 'Dados do lançamento fixo inválidos';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  IF p_category IS NOT NULL AND NOT EXISTS (
    SELECT FROM public.categories
    WHERE id = p_category AND user_id = v_uid AND type = p_type
  ) THEN RAISE EXCEPTION 'Categoria incompatível com o lançamento'; END IF;
  IF p_credit_card IS NOT NULL AND NOT EXISTS (
    SELECT FROM public.credit_cards
    WHERE id = p_credit_card AND user_id = v_uid
  ) THEN RAISE EXCEPTION 'Cartão de crédito inválido'; END IF;
  INSERT INTO public.fixed_expenses
    (user_id, category_id, type, amount, description, valid_from, due_day, credit_card_id)
    VALUES (v_uid, p_category, p_type, round(p_amount,2), trim(p_description),
            date_trunc('month', p_valid_from::timestamp)::date,
            p_due_day, p_credit_card);
END;
$$;

-- ── 3. finops_materialize_fixed  (propaga credit_card_id e is_paid) ─
CREATE OR REPLACE FUNCTION public.finops_materialize_fixed(p_month date)
RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE
  v_uid  uuid := auth.uid();
  v_month date := date_trunc('month', p_month::timestamp)::date;
  v_next  date := (v_month + INTERVAL '1 month')::date;
BEGIN
  IF v_uid IS NULL OR p_month IS NULL THEN RAISE EXCEPTION 'Sessão ou mês inválido'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  INSERT INTO public.transactions
    (user_id, category_id, type, amount, description, date,
     is_fixed, fixed_expense_id, fixed_occurrence_month,
     credit_card_id, is_paid)
  SELECT
    v_uid, f.category_id, f.type, f.amount, f.description,
    v_month + LEAST(GREATEST(coalesce(f.due_day, 1), 1),
                    EXTRACT(day FROM v_next - 1)::integer) - 1,
    TRUE, f.id, v_month,
    f.credit_card_id,
    CASE WHEN f.credit_card_id IS NOT NULL AND f.type = 'expense' THEN false ELSE NULL END
  FROM public.fixed_expenses f
  WHERE f.user_id = v_uid
    AND (f.active OR f.valid_until IS NOT NULL)
    AND date_trunc('month', f.valid_from::timestamp)::date <= v_month
    AND (f.valid_until IS NULL OR v_month < f.valid_until)
    AND NOT EXISTS (
      SELECT FROM public.fixed_skipped s
      WHERE s.user_id = v_uid AND s.fixed_expense_id = f.id
        AND s.month = to_char(v_month, 'YYYY-MM'))
    AND NOT EXISTS (
      SELECT FROM public.transactions t
      WHERE t.user_id = v_uid AND t.fixed_expense_id = f.id AND t.is_fixed
        AND (t.fixed_occurrence_month = v_month OR
             (t.fixed_occurrence_month IS NULL AND t.date >= v_month AND t.date < v_next)))
  ON CONFLICT (user_id, fixed_expense_id, fixed_occurrence_month)
    WHERE is_fixed AND fixed_expense_id IS NOT NULL AND fixed_occurrence_month IS NOT NULL
  DO NOTHING;
END;
$$;

-- ── 4. finops_create_installment  (adiciona p_credit_card) ───
CREATE OR REPLACE FUNCTION public.finops_create_installment(
  p_description text, p_amount numeric, p_count integer,
  p_start date, p_category uuid,
  p_credit_card uuid DEFAULT NULL
) RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path = '' AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_id  uuid;
BEGIN
  IF v_uid IS NULL OR coalesce(length(trim(p_description)), 0) = 0 OR p_start IS NULL OR
     NOT coalesce(p_count BETWEEN 1 AND 120, false) OR
     NOT coalesce(round(p_amount,2) > 0 AND round(p_amount,2) * p_count < 10000000000, false) THEN
    RAISE EXCEPTION 'Dados do parcelamento inválidos';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(v_uid::text, 0));
  IF p_category IS NOT NULL AND NOT EXISTS (
    SELECT FROM public.categories c
    WHERE c.id = p_category AND c.user_id = v_uid AND c.type = 'expense'
  ) THEN RAISE EXCEPTION 'Categoria incompatível com a despesa'; END IF;
  IF p_credit_card IS NOT NULL AND NOT EXISTS (
    SELECT FROM public.credit_cards
    WHERE id = p_credit_card AND user_id = v_uid
  ) THEN RAISE EXCEPTION 'Cartão de crédito inválido'; END IF;

  INSERT INTO public.installments
    (user_id, category_id, description, total_amount, installment_amount, total_parcelas, start_date)
    VALUES (v_uid, p_category, trim(p_description),
            round(p_amount, 2)*p_count, round(p_amount, 2), p_count, p_start)
    RETURNING id INTO v_id;

  INSERT INTO public.transactions
    (user_id, category_id, type, amount, description, date,
     installment_id, installment_number, credit_card_id, is_paid)
  SELECT
    v_uid, p_category, 'expense', round(p_amount, 2),
    format('%s (%s/%s)', trim(p_description), n, p_count),
    public.finops_schedule_date(p_start, n-1),
    v_id, n,
    p_credit_card,
    CASE WHEN p_credit_card IS NOT NULL THEN false ELSE NULL END
  FROM generate_series(1, p_count) n;
END;
$$;

-- ── 5. Revogar/conceder para novas assinaturas ────────────────
REVOKE EXECUTE ON FUNCTION public.finops_create_fixed(text,numeric,text,uuid,date,integer,uuid)
  FROM public, anon;
GRANT  EXECUTE ON FUNCTION public.finops_create_fixed(text,numeric,text,uuid,date,integer,uuid)
  TO authenticated;

REVOKE EXECUTE ON FUNCTION public.finops_create_installment(text,numeric,integer,date,uuid,uuid)
  FROM public, anon;
GRANT  EXECUTE ON FUNCTION public.finops_create_installment(text,numeric,integer,date,uuid,uuid)
  TO authenticated;

REVOKE EXECUTE ON FUNCTION public.finops_materialize_fixed(date) FROM public, anon;
GRANT  EXECUTE ON FUNCTION public.finops_materialize_fixed(date) TO authenticated;
