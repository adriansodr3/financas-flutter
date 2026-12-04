"""Apply the vetted SQL for the finance app through Supabase's Management API."""
import argparse
import json
import os
import re
import sys
from pathlib import Path
from urllib import error, request

PROJECT = "cogmxnspkpqycygqlvwu"
FILES = (
    "20261204000100_recurring_installments.sql",
    "20261204000200_investments.sql",
    "20261204000300_account_safety.sql",
    "20261204000400_category_history.sql",
)
SCHEMA_SQL = """
SELECT
  to_regclass('public.categories') IS NOT NULL
  AND to_regclass('public.transactions') IS NOT NULL
  AND to_regclass('public.fixed_expenses') IS NOT NULL
  AND to_regclass('public.fixed_skipped') IS NOT NULL
  AND to_regclass('public.installments') IS NOT NULL
  AND to_regclass('public.user_profiles') IS NOT NULL
  AND to_regclass('public.push_subscriptions') IS NOT NULL AS expected_schema;
"""
READINESS_SQL = """
SELECT
  EXISTS (
    SELECT 1 FROM auth.users u JOIN public.user_profiles p ON u.id = p.id
    WHERE lower(u.email) = 'adriansodre1@gmail.com' AND p.status = 'approved'
  ) AS owner_approved,
  NOT EXISTS (
    SELECT 1 FROM auth.users u LEFT JOIN public.user_profiles p ON u.id = p.id
    WHERE p.id IS NULL
  ) AS existing_profiles_preserved;
"""
VERIFY_SQL = """
SELECT
  to_regprocedure('public.finops_materialize_fixed(date)') IS NOT NULL
  AND to_regprocedure('public.create_investment_with_transaction(text,numeric,text,date,text)') IS NOT NULL
  AND to_regprocedure('public.reset_all_finance_data()') IS NOT NULL
  AND to_regprocedure('public.delete_unused_finance_category(uuid)') IS NOT NULL
  AS released;
"""

PAYMENTS_FILE = "20261204000500_expense_payments.sql"
PAYMENTS_VERIFY_SQL = """
SELECT
  EXISTS (SELECT FROM pg_attribute
    WHERE attrelid = 'public.transactions'::regclass AND attname = 'is_paid'
    AND atttypid = 'boolean'::regtype AND NOT attisdropped)
  AND EXISTS (SELECT FROM pg_trigger
    WHERE tgrelid = 'public.transactions'::regclass
    AND tgname = 'finops_default_expense_payment' AND tgenabled = 'O')
  AND to_regprocedure('public.finops_set_expense_paid(uuid,boolean)') IS NOT NULL
  AS released;
"""

class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def query(sql, *, read_only):
    token = os.environ.get("SUPABASE_ACCESS_TOKEN")
    if not token:
        raise SystemExit("SUPABASE_ACCESS_TOKEN não está configurado neste repositório.")
    req = request.Request(
        f"https://api.supabase.com/v1/projects/{PROJECT}/database/query",
        data=json.dumps({"query": sql, "read_only": read_only}).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
        method="POST",
    )
    try:
        with request.build_opener(NoRedirect()).open(req, timeout=65) as response:
            return json.load(response)
    except error.HTTPError as exc:
        try:
            body = json.loads(exc.read())
            code = body.get("code")
        except (ValueError, AttributeError):
            code = None
        safe_code = re.fullmatch(r"[A-Za-z0-9_-]{1,40}", str(code or ""))
        detail = f", código {safe_code.group()}" if safe_code else ""
        raise SystemExit(f"Supabase recusou a consulta (HTTP {exc.code}{detail}). Nenhum segredo foi exibido.") from None
    except (error.URLError, TimeoutError):
        raise SystemExit("Não foi possível confirmar a resposta do Supabase. Confira o estado antes de repetir.") from None

def row_matches(sql, keys):
    data = query(sql, read_only=True)
    return isinstance(data, list) and len(data) == 1 and all(data[0].get(key) is True for key in keys)

def migration_sql(files=FILES):
    root = Path(__file__).resolve().parents[2] / "supabase" / "migrations"
    chunks = []
    for name in files:
        source = (root / name).read_text()
        # One outer transaction; strip only standalone, unindented wrappers.
        source = re.sub(r"^(?:BEGIN|COMMIT);[ \t]*$", "", source, flags=re.MULTILINE)
        chunks.append(source)
    return "BEGIN;\nSET LOCAL lock_timeout='8s';\nSET LOCAL statement_timeout='45s';\n" + "\n".join(chunks) + "\nCOMMIT;"

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("check", "apply", "apply-payments", "check-payments"))
    args = parser.parse_args()
    if not row_matches(SCHEMA_SQL, ("expected_schema",)):
        raise SystemExit("O projeto não tem o esquema esperado. Migração não iniciada.")
    if not row_matches(READINESS_SQL, ("owner_approved", "existing_profiles_preserved")):
        raise SystemExit("Perfis existentes exigem verificação antes da atualização. Migração não iniciada.")
    print("Projeto e perfis verificados (sem exibir dados).", flush=True)
    if args.mode == "apply":
        query(migration_sql(), read_only=False)
        if not row_matches(VERIFY_SQL, ("released",)):
            raise SystemExit("A resposta não confirmou todos os recursos da migração.")
        print("Migrações aplicadas e funções SQL confirmadas.", flush=True)
    if args.mode == "apply-payments":
        if not row_matches(VERIFY_SQL, ("released",)):
            raise SystemExit("A atualização anterior não está disponível. Migração não iniciada.")
        query(migration_sql((PAYMENTS_FILE,)), read_only=False)
    if args.mode in ("apply-payments", "check-payments"):
        if not row_matches(PAYMENTS_VERIFY_SQL, ("released",)):
            raise SystemExit("O esquema de pagamentos não foi confirmado.")
        print("Esquema e função de pagamentos confirmados.", flush=True)

if __name__ == "__main__":
    main()
