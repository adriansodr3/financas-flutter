-- ============================================================
-- Migration: adiciona closing_day à tabela credit_cards
-- closing_day: último dia do ciclo de faturamento.
-- Compras após closing_day vão para o vencimento do mês seguinte.
-- Default = 1 para cartões já cadastrados (usuário deve atualizar).
-- ============================================================

ALTER TABLE credit_cards
  ADD COLUMN IF NOT EXISTS closing_day int NOT NULL DEFAULT 1
    CHECK (closing_day BETWEEN 1 AND 31);
