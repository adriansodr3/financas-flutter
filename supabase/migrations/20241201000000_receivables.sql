-- ============================================================
-- Migration: A receber e a pagar (receivables)
-- Adiciona tabela de itens em aberto/concluídos, separados dos
-- lançamentos reais. Um lançamento só é criado na baixa.
-- ============================================================

-- ── Tabela principal ─────────────────────────────────────────

CREATE TABLE IF NOT EXISTS receivables (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id        uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  type           text NOT NULL CHECK (type IN ('income', 'expense')),
  amount         numeric(14,2) NOT NULL CHECK (amount > 0),
  description    text NOT NULL,
  person_name    text,
  due_date       date NOT NULL,
  actual_date    date,
  status         text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'settled')),
  category_id    uuid REFERENCES categories(id) ON DELETE SET NULL,
  transaction_id uuid REFERENCES transactions(id) ON DELETE SET NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS receivables_user_id_idx     ON receivables(user_id);
CREATE INDEX IF NOT EXISTS receivables_user_status_idx ON receivables(user_id, status);

-- ── Row Level Security ────────────────────────────────────────

ALTER TABLE receivables ENABLE ROW LEVEL SECURITY;

CREATE POLICY "user_manages_own_receivables"
  ON receivables FOR ALL
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ── Trigger: updated_at ───────────────────────────────────────

CREATE OR REPLACE FUNCTION set_receivables_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER receivables_updated_at
  BEFORE UPDATE ON receivables
  FOR EACH ROW EXECUTE FUNCTION set_receivables_updated_at();

-- ── Função atômica de baixa ───────────────────────────────────
-- Cria o lançamento e marca o item como concluído em uma única
-- transação. Protege contra duplo clique via FOR UPDATE.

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
  v_rec  receivables%ROWTYPE;
  v_tx_id uuid;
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
    -- Despesas já saíram: is_paid = true; receitas não têm este controle
    CASE WHEN v_rec.type = 'expense' THEN true ELSE null END
  )
  RETURNING id INTO v_tx_id;

  -- Marca o item como concluído
  UPDATE receivables
  SET status         = 'settled',
      actual_date    = p_actual_date,
      transaction_id = v_tx_id
  WHERE id = p_id;

  RETURN v_tx_id;
END;
$$;

-- ── Função atômica de reversão de baixa ──────────────────────
-- Retorna 'ok' se revertido, 'tx_modified' se o lançamento
-- vinculado foi editado manualmente (usuário decide o que fazer).

CREATE OR REPLACE FUNCTION finops_unsettle_receivable(
  p_id uuid
)
RETURNS text          -- 'ok' | 'tx_modified' | 'tx_missing_ok'
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rec receivables%ROWTYPE;
  v_tx  transactions%ROWTYPE;
BEGIN
  -- Bloqueia e valida
  SELECT * INTO v_rec
  FROM receivables
  WHERE id = p_id
    AND user_id = auth.uid()
    AND status = 'settled'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Item não encontrado ou não está concluído (id=%)', p_id
      USING ERRCODE = 'P0002';
  END IF;

  -- Sem vínculo (edge case): apenas reverte o item
  IF v_rec.transaction_id IS NULL THEN
    UPDATE receivables
    SET status = 'open', actual_date = null, transaction_id = null
    WHERE id = p_id;
    RETURN 'ok';
  END IF;

  -- Verifica se o lançamento ainda existe
  SELECT * INTO v_tx
  FROM transactions
  WHERE id = v_rec.transaction_id
    AND user_id = auth.uid();

  IF NOT FOUND THEN
    -- Lançamento já foi removido externamente — reverte só o item
    UPDATE receivables
    SET status = 'open', actual_date = null, transaction_id = null
    WHERE id = p_id;
    RETURN 'tx_missing_ok';
  END IF;

  -- Detecta modificação manual: compara campos relevantes
  IF v_tx.amount       != v_rec.amount
  OR v_tx.description  != v_rec.description
  OR v_tx.date         != v_rec.actual_date
  OR COALESCE(v_tx.category_id::text, '') != COALESCE(v_rec.category_id::text, '')
  THEN
    RETURN 'tx_modified';
  END IF;

  -- Seguro: remove o lançamento e reverte o item
  DELETE FROM transactions
  WHERE id = v_rec.transaction_id AND user_id = auth.uid();

  UPDATE receivables
  SET status = 'open', actual_date = null, transaction_id = null
  WHERE id = p_id;

  RETURN 'ok';
END;
$$;

-- ── Permissões para usuários autenticados ─────────────────────

GRANT EXECUTE ON FUNCTION finops_settle_receivable(uuid, date)   TO authenticated;
GRANT EXECUTE ON FUNCTION finops_unsettle_receivable(uuid)       TO authenticated;
