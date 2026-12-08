-- ============================================================
-- Migration: Duração da recorrência em receivables
-- Adiciona recurrence_end_type, recurrence_end_date,
-- recurrence_max_occurrences e recurrence_occurrence_index.
-- Atualiza finops_settle_receivable para respeitar o limite.
-- ============================================================

ALTER TABLE receivables
  ADD COLUMN IF NOT EXISTS recurrence_end_type         text
    DEFAULT 'forever'
    CHECK (recurrence_end_type IN ('forever','until_date','occurrences')),
  ADD COLUMN IF NOT EXISTS recurrence_end_date         date,
  ADD COLUMN IF NOT EXISTS recurrence_max_occurrences  integer
    CHECK (recurrence_max_occurrences IS NULL OR recurrence_max_occurrences >= 1),
  -- índice da ocorrência (1 = original, 2 = primeira renovação, …)
  ADD COLUMN IF NOT EXISTS recurrence_occurrence_index integer NOT NULL DEFAULT 1;

-- ── Recria finops_settle_receivable com suporte a duração ────

CREATE OR REPLACE FUNCTION finops_settle_receivable(
  p_id          uuid,
  p_actual_date date
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rec        receivables%ROWTYPE;
  v_tx_id      uuid;
  v_next_date  date;
  v_next_index integer;
BEGIN
  SELECT * INTO v_rec
  FROM receivables
  WHERE id = p_id
    AND user_id = auth.uid()
    AND status = 'open'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item não encontrado ou já baixado (id=%)', p_id
      USING ERRCODE = 'P0002';
  END IF;

  -- Cria o lançamento real
  INSERT INTO transactions (
    user_id, type, amount, description, date,
    category_id, is_fixed, is_paid
  ) VALUES (
    auth.uid(),
    v_rec.type,
    v_rec.amount,
    v_rec.description,
    p_actual_date,
    v_rec.category_id,
    false,
    CASE WHEN v_rec.type = 'expense' THEN true ELSE null END
  )
  RETURNING id INTO v_tx_id;

  -- Marca como concluído
  UPDATE receivables
  SET status         = 'settled',
      actual_date    = p_actual_date,
      transaction_id = v_tx_id
  WHERE id = p_id;

  -- Cria próxima ocorrência se recorrente e dentro do prazo
  IF v_rec.is_recurring
     AND v_rec.recurrence_period IS NOT NULL
     AND v_rec.recurrence_due_day IS NOT NULL
  THEN
    -- Calcula data da próxima ocorrência
    v_next_date := CASE v_rec.recurrence_period
      WHEN 'monthly'    THEN v_rec.due_date + INTERVAL '1 month'
      WHEN 'quarterly'  THEN v_rec.due_date + INTERVAL '3 months'
      WHEN 'semiannual' THEN v_rec.due_date + INTERVAL '6 months'
      WHEN 'annual'     THEN v_rec.due_date + INTERVAL '12 months'
    END;

    -- Ajusta para o dia correto (clamp ao último dia do mês)
    v_next_date := make_date(
      EXTRACT(YEAR  FROM v_next_date)::int,
      EXTRACT(MONTH FROM v_next_date)::int,
      LEAST(
        v_rec.recurrence_due_day,
        EXTRACT(DAY FROM (date_trunc('month', v_next_date) + INTERVAL '1 month' - INTERVAL '1 day'))::int
      )
    );

    v_next_index := COALESCE(v_rec.recurrence_occurrence_index, 1) + 1;

    -- Verifica limite por data
    IF v_rec.recurrence_end_type = 'until_date'
       AND v_rec.recurrence_end_date IS NOT NULL
       AND v_next_date > v_rec.recurrence_end_date
    THEN
      RETURN v_tx_id;  -- expirou, não cria próxima
    END IF;

    -- Verifica limite por número de ocorrências
    IF v_rec.recurrence_end_type = 'occurrences'
       AND v_rec.recurrence_max_occurrences IS NOT NULL
       AND v_next_index > v_rec.recurrence_max_occurrences
    THEN
      RETURN v_tx_id;  -- atingiu o máximo, não cria próxima
    END IF;

    INSERT INTO receivables (
      user_id, type, amount, description,
      person_name, due_date, status,
      category_id, is_recurring,
      recurrence_period, recurrence_due_day,
      recurrence_end_type, recurrence_end_date, recurrence_max_occurrences,
      recurrence_occurrence_index,
      recurrence_parent_id
    ) VALUES (
      auth.uid(),
      v_rec.type,
      v_rec.amount,
      v_rec.description,
      v_rec.person_name,
      v_next_date,
      'open',
      v_rec.category_id,
      true,
      v_rec.recurrence_period,
      v_rec.recurrence_due_day,
      v_rec.recurrence_end_type,
      v_rec.recurrence_end_date,
      v_rec.recurrence_max_occurrences,
      v_next_index,
      p_id
    );
  END IF;

  RETURN v_tx_id;
END;
$$;
