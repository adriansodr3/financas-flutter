-- Apply after the account approval schema. Existing statuses are not modified.
ALTER TABLE public.user_profiles ENABLE ROW LEVEL SECURITY;

-- A name alone does not limit a policy to service_role.
DROP POLICY IF EXISTS "service_role_all" ON public.user_profiles;
DROP POLICY IF EXISTS "user_own_profile" ON public.user_profiles;
CREATE POLICY "user_own_profile" ON public.user_profiles
  FOR SELECT TO authenticated USING ((SELECT auth.uid()) = id);
DROP POLICY IF EXISTS "limit_profile_reads_to_owner" ON public.user_profiles;
CREATE POLICY "limit_profile_reads_to_owner" ON public.user_profiles
  AS RESTRICTIVE FOR SELECT TO authenticated USING ((SELECT auth.uid()) = id);
REVOKE ALL ON TABLE public.user_profiles FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.user_profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_profiles TO service_role;

-- Reset as the calling user in one transaction. Keep existing RLS checks.
-- Without this RPC the app must fail safely, never fall back to partial deletes.
CREATE OR REPLACE FUNCTION public.reset_all_finance_data()
RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  caller_id uuid := auth.uid();
BEGIN
  IF caller_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.user_profiles
    WHERE id = caller_id AND status = 'approved'
  ) THEN
    RAISE EXCEPTION 'Conta precisa estar aprovada para resetar os dados.'
      USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.investments WHERE user_id = caller_id;
  DELETE FROM public.transactions WHERE user_id = caller_id;
  DELETE FROM public.fixed_skipped WHERE user_id = caller_id;
  DELETE FROM public.fixed_expenses WHERE user_id = caller_id;
  DELETE FROM public.installments WHERE user_id = caller_id;
  DELETE FROM public.categories WHERE user_id = caller_id;

  INSERT INTO public.categories (user_id, name, type, icon, color)
  VALUES
    (caller_id, 'Salario', 'income', 'work', '#22c55e'),
    (caller_id, 'Freelance', 'income', 'computer', '#10b981'),
    (caller_id, 'Outros', 'income', 'add_circle', '#8b5cf6'),
    (caller_id, 'Moradia', 'expense', 'home', '#ef4444'),
    (caller_id, 'Alimentacao', 'expense', 'restaurant', '#f97316'),
    (caller_id, 'Transporte', 'expense', 'directions_car', '#eab308'),
    (caller_id, 'Saude', 'expense', 'favorite', '#14b8a6'),
    (caller_id, 'Educacao', 'expense', 'school', '#6366f1'),
    (caller_id, 'Lazer', 'expense', 'celebration', '#ec4899'),
    (caller_id, 'Contas', 'expense', 'receipt_long', '#64748b'),
    (caller_id, 'Roupas', 'expense', 'checkroom', '#a855f7'),
    (caller_id, 'Outros', 'expense', 'more_horiz', '#94a3b8')
  ON CONFLICT (user_id, name, type) DO NOTHING;
END;
$$;

REVOKE ALL ON FUNCTION public.reset_all_finance_data() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reset_all_finance_data() TO authenticated;
