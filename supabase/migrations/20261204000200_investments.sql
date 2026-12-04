-- Use an explicit one-to-one link. Never infer links for existing records.
BEGIN;

CREATE TABLE IF NOT EXISTS public.investments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  name text NOT NULL,
  amount numeric(12, 2) NOT NULL,
  type text NOT NULL CHECK (type IN ('aporte', 'resgate', 'rendimento')),
  date date NOT NULL,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.investments ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.investments TO authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_policies
    WHERE schemaname = 'public' AND tablename = 'investments'
      AND policyname = 'investments_own_rows_atomic'
  ) THEN
    CREATE POLICY investments_own_rows_atomic ON public.investments
      FOR ALL TO authenticated
      USING (auth.uid() = user_id)
      WITH CHECK (auth.uid() = user_id);
  END IF;
END;
$$;

ALTER TABLE public.investments ADD COLUMN IF NOT EXISTS transaction_id uuid;
CREATE UNIQUE INDEX IF NOT EXISTS investments_linked_transaction_key
  ON public.investments (transaction_id)
  WHERE transaction_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS transactions_id_user_id_key_for_investments
  ON public.transactions (id, user_id);

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_constraint
    WHERE conrelid = 'public.investments'::regclass
      AND conname = 'investment_transaction_owned_fk'
  ) THEN
    ALTER TABLE public.investments
      ADD CONSTRAINT investment_transaction_owned_fk
      FOREIGN KEY (transaction_id, user_id)
      REFERENCES public.transactions (id, user_id)
      ON DELETE NO ACTION;
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_investment_with_transaction(
  p_name text,
  p_amount numeric,
  p_type text,
  p_date date,
  p_notes text DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_transaction uuid;
  v_investment uuid;
  v_amount numeric(12, 2);
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'INVESTMENT_AUTH_REQUIRED' USING ERRCODE = '42501';
  END IF;
  IF p_name IS NULL OR pg_catalog.btrim(p_name) = '' OR p_date IS NULL
     OR p_type IS NULL OR p_type NOT IN ('aporte', 'resgate', 'rendimento')
     OR p_amount IS NULL OR p_amount::text IN ('NaN', 'Infinity', '-Infinity')
     OR p_amount < 0.01 OR p_amount > 9999999999.99
     OR pg_catalog.round(p_amount, 2) <> p_amount THEN
    RAISE EXCEPTION 'INVESTMENT_INVALID_INPUT' USING ERRCODE = '22023';
  END IF;
  v_amount := p_amount;

  IF p_type IN ('aporte', 'resgate') THEN
    INSERT INTO public.transactions (user_id, type, amount, description, date, is_fixed)
    VALUES (
      v_user, CASE p_type WHEN 'aporte' THEN 'expense' ELSE 'income' END, v_amount,
      CASE p_type WHEN 'aporte' THEN 'Investimento: ' ELSE 'Resgate: ' END
        || pg_catalog.btrim(p_name),
      p_date, false
    ) RETURNING id INTO v_transaction;
  END IF;

  INSERT INTO public.investments (user_id, name, amount, type, date, notes, transaction_id)
  VALUES (v_user, pg_catalog.btrim(p_name), v_amount, p_type, p_date, p_notes, v_transaction)
  RETURNING id INTO v_investment;
  RETURN v_investment;
END;
$$;

CREATE OR REPLACE FUNCTION public.delete_investment_with_transaction(
  p_id uuid
) RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_investment public.investments%ROWTYPE;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'INVESTMENT_AUTH_REQUIRED' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_investment
  FROM public.investments
  WHERE id = p_id AND user_id = v_user
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVESTMENT_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;
  IF v_investment.type IN ('aporte', 'resgate') AND v_investment.transaction_id IS NULL THEN
    RAISE EXCEPTION 'INVESTMENT_LEGACY_UNLINKED' USING ERRCODE = 'P0001';
  END IF;

  DELETE FROM public.investments WHERE id = p_id AND user_id = v_user;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'INVESTMENT_NOT_FOUND' USING ERRCODE = 'P0002';
  END IF;

  IF v_investment.transaction_id IS NOT NULL THEN
    DELETE FROM public.transactions
    WHERE id = v_investment.transaction_id AND user_id = v_user
      AND type = CASE v_investment.type WHEN 'aporte' THEN 'expense' WHEN 'resgate' THEN 'income' END
      AND amount = v_investment.amount AND date = v_investment.date
      AND description = CASE v_investment.type
        WHEN 'aporte' THEN 'Investimento: ' || v_investment.name
        WHEN 'resgate' THEN 'Resgate: ' || v_investment.name END;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'INVESTMENT_LINK_MISMATCH' USING ERRCODE = 'P0001';
    END IF;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.create_investment_with_transaction(text, numeric, text, date, text)
  FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.delete_investment_with_transaction(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_investment_with_transaction(text, numeric, text, date, text)
  TO authenticated;
GRANT EXECUTE ON FUNCTION public.delete_investment_with_transaction(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
