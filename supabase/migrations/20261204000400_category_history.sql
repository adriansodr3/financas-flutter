-- Keep references intact while deleting unused categories.
CREATE OR REPLACE FUNCTION public.delete_unused_finance_category(p_id uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $$
DECLARE
  caller uuid := auth.uid();
BEGIN
  IF caller IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;
  PERFORM 1 FROM public.categories WHERE id = p_id AND user_id = caller FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Category not found' USING ERRCODE = 'P0002';
  END IF;

  IF EXISTS (SELECT 1 FROM public.transactions WHERE user_id = caller AND category_id = p_id)
    OR EXISTS (SELECT 1 FROM public.fixed_expenses WHERE user_id = caller AND category_id = p_id)
    OR EXISTS (SELECT 1 FROM public.installments WHERE user_id = caller AND category_id = p_id)
  THEN RETURN false;
  END IF;

  DELETE FROM public.categories WHERE id = p_id AND user_id = caller;
  RETURN FOUND;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_unused_finance_category(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_unused_finance_category(uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
