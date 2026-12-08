-- ============================================================
-- Migration: Cartões de crédito
-- Tabela de cartões + colunas credit_card_id e purchase_date
-- em transactions. A coluna date em transactions continua sendo
-- o vencimento da fatura (usado em dashboard, saldo, relatórios).
-- purchase_date é a data real da compra, apenas para exibição.
-- ============================================================

-- ── Tabela de cartões ─────────────────────────────────────────

CREATE TABLE IF NOT EXISTS credit_cards (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id     uuid        NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  name        text        NOT NULL,
  billing_day int         NOT NULL CHECK (billing_day BETWEEN 1 AND 31),
  archived    bool        NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS credit_cards_user_id_idx ON credit_cards(user_id);

-- ── Row Level Security ────────────────────────────────────────

ALTER TABLE credit_cards ENABLE ROW LEVEL SECURITY;

CREATE POLICY "user_manages_own_credit_cards"
  ON credit_cards FOR ALL
  USING  (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ── Trigger: updated_at ───────────────────────────────────────

CREATE OR REPLACE FUNCTION set_credit_cards_updated_at()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$;

CREATE TRIGGER credit_cards_updated_at
  BEFORE UPDATE ON credit_cards
  FOR EACH ROW EXECUTE FUNCTION set_credit_cards_updated_at();

-- ── Novas colunas em transactions ─────────────────────────────
-- credit_card_id: cartão usado (NULL = não é compra no cartão)
-- purchase_date:  data real da compra (NULL = não informada)

ALTER TABLE transactions
  ADD COLUMN IF NOT EXISTS credit_card_id uuid REFERENCES credit_cards(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS purchase_date  date;

CREATE INDEX IF NOT EXISTS transactions_credit_card_idx
  ON transactions(credit_card_id) WHERE credit_card_id IS NOT NULL;
