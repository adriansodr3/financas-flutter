-- Editar parcelamento passa a aceitar o cartão. p_set_card = false (padrão,
-- usado por clientes antigos) mantém o vínculo; true grava p_credit_card,
-- inclusive NULL para remover.
DO $do$
DECLARE
  v_old text := pg_get_functiondef('public.finops_modify_installment(uuid,text,numeric,integer,date,uuid,date)'::regprocedure);
  v_new text;
BEGIN
  v_new := replace(v_old,
    'p_category uuid, p_from date)',
    'p_category uuid, p_from date, p_credit_card uuid DEFAULT NULL, p_set_card boolean DEFAULT false)');
  IF v_new = v_old OR position(E'\n  update public.installments set\n' in v_new) = 0 THEN
    RAISE EXCEPTION 'finops_modify_installment inesperada; migração não aplicada';
  END IF;
  v_new := replace(v_new, E'\n  update public.installments set\n', $sql$
  -- A compra é de um único cartão: o vínculo vale para todas as parcelas.
  if coalesce(p_set_card, false) then
    if p_credit_card is not null and not exists (
      select from public.credit_cards c where c.id = p_credit_card and c.user_id = v_uid
    ) then raise exception 'Cartão de crédito inválido'; end if;
    update public.transactions t set credit_card_id = p_credit_card
      where t.user_id = v_uid and t.installment_id = p_id
        and t.credit_card_id is distinct from p_credit_card;
  end if;

  update public.installments set
$sql$);
  DROP FUNCTION public.finops_modify_installment(uuid,text,numeric,integer,date,uuid,date);
  EXECUTE v_new;
END;
$do$;

REVOKE ALL ON FUNCTION public.finops_modify_installment(uuid,text,numeric,integer,date,uuid,date,uuid,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finops_modify_installment(uuid,text,numeric,integer,date,uuid,date,uuid,boolean) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';
