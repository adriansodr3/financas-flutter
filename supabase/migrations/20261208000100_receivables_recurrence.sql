-- ============================================================
-- Migration: Recorrência em A receber / A pagar
-- Adiciona is_recurring, recurrence_period, recurrence_due_day
-- e recurrence_parent_id à tabela receivables.
-- Atualiza finops_settle_receivable para criar a próxima
-- ocorrência automaticamente ao baixar um item recorrente.
-- ============================================================

ALTER TABLE receivables
  ADD COLUMN IF NOT EXISTS is_recurring       boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS recurrence_period  text
    CHECK (recurrence_period IN ('monthly','quarterly','semiannual','annual')),
  ADD COLUMN IF NOT EXISTS recurrence_due_day integer
    CHECK (recurrence_due_day BETWEEN 1 AND 31),
  ADD COLUMN IF NOT EXISTS recurrence_parent_id uuid
    REFERENCES receivables(id) ON DELETE SET NULL;

-- ── Recria a função de baixa com suporte a recorrência ───────

CREATE OR REPLACE FUNCTION finops_settle_receivable(
  p_id          uuid,
  p_actual_date date
)
RETURNS uuid          -- id do lançamento criado
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rec        receivables%ROWTYPE;
  v_tx_id      uuid;
  v_next_date  date;
BEGIN
  -- Bloqueia a linha e valida que ainda está em aberto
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

  -- Marca o item como concluído
  UPDATE receivables
  SET status         = 'settled',
      actual_date    = p_actual_date,
      transaction_id = v_tx_id
  WHERE id = p_id;

  -- Se for recorrente, cria a próxima ocorrência
  IF v_rec.is_recurring AND v_rec.recurrence_period IS NOT NULL AND v_rec.recurrence_due_day IS NOT NULL THEN
    -- Calcula o mês base da próxima ocorrência
    v_next_date := CASE v_rec.recurrence_period
      WHEN 'monthly'    THEN v_rec.due_date + INTERVAL '1 month'
      WHEN 'quarterly'  THEN v_rec.due_date + INTERVAL '3 months'
      WHEN 'semiannual' THEN v_rec.due_date + INTERVAL '6 months'
      WHEN 'annual'     THEN v_rec.due_date + INTERVAL '12 months'
    END;

    -- Ajusta para o dia correto (clamp para o último dia do mês se necessário)
    v_next_date := make_date(
      EXTRACT(YEAR  FROM v_next_date)::int,
      EXTRACT(MONTH FROM v_next_date)::int,
      LEAST(
        v_rec.recurrence_due_day,
        EXTRACT(DAY FROM (date_trunc('month', v_next_date) + INTERVAL '1 month' - INTERVAL '1 day'))::int
      )
    );

    INSERT INTO receivables (
      user_id, type, amount, description,
      person_name, due_date, status,
      category_id, is_recurring,
      recurrence_period, recurrence_due_day, recurrence_parent_id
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
      p_id
    );
  END IF;

  RETURN v_tx_id;
END;
$$;
