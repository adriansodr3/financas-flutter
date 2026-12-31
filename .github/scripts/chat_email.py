"""Texto do email de troca da senha das conversas (modelo de link de acesso).

O app entra só com senha, então esse modelo não tem outro uso no projeto.
"""
import json
import os
import sys
from pathlib import Path
from urllib import error, request

URL = "https://api.supabase.com/v1/projects/cogmxnspkpqycygqlvwu/config/auth"
SUBJECT = "Crie uma nova senha das conversas"


def call(body=None):
    req = request.Request(URL, data=json.dumps(body).encode() if body else None, method="PATCH" if body else "GET",
        headers={"Authorization": f"Bearer {os.environ['SUPABASE_ACCESS_TOKEN']}", "Content-Type": "application/json",
                 "User-Agent": "financas-ci"})
    try:
        with request.urlopen(req, timeout=60) as response:
            return json.load(response)
    except error.HTTPError as exc:
        raise SystemExit(f"Supabase recusou a consulta (HTTP {exc.code}).") from None


config = call()
print("Endereço do app:", config.get("site_url"))
print("Endereços permitidos:", config.get("uri_allow_list"))
print("Servidor de email próprio:", bool(config.get("smtp_host")))
print("Limite de emails por hora:", config.get("rate_limit_email_sent"))
print("Assunto atual:", config.get("mailer_subjects_magic_link"))
print("Texto atual:", config.get("mailer_templates_magic_link_content"))
if "--apply" in sys.argv:
    content = (Path(__file__).resolve().parents[2] / "supabase/templates/chat_password.html").read_text()
    after = call({"mailer_subjects_magic_link": SUBJECT, "mailer_templates_magic_link_content": content})
    if after.get("mailer_templates_magic_link_content") != content or after.get("mailer_subjects_magic_link") != SUBJECT:
        raise SystemExit("O Supabase não confirmou o novo texto.")
    print("Novo texto gravado e conferido.")
