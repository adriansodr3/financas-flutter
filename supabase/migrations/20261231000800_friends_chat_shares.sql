-- Amigos, conversas cifradas de ponta a ponta e compartilhamento só de leitura.
-- As tabelas não são acessíveis pelo app (exceto ler mensagens próprias); tudo
-- passa por funções que conferem quem está pedindo.

CREATE SCHEMA social;
REVOKE ALL ON SCHEMA social FROM PUBLIC;
GRANT USAGE ON SCHEMA social TO authenticated, service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA social REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- ── Nome ─────────────────────────────────────────────────────
ALTER TABLE public.user_profiles
  ADD COLUMN first_name text CHECK (char_length(first_name) BETWEEN 1 AND 40),
  ADD COLUMN last_name  text CHECK (char_length(last_name)  BETWEEN 1 AND 60);

CREATE FUNCTION public.social_set_name(p_first text, p_last text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v_first text := trim(regexp_replace(regexp_replace(coalesce(p_first, ''), '[[:cntrl:]<>]', '', 'g'), '\s+', ' ', 'g'));
  v_last  text := trim(regexp_replace(regexp_replace(coalesce(p_last,  ''), '[[:cntrl:]<>]', '', 'g'), '\s+', ' ', 'g'));
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sua sessão expirou. Entre de novo.'; END IF;
  IF char_length(v_first) NOT BETWEEN 1 AND 40 OR char_length(v_last) NOT BETWEEN 1 AND 60 THEN
    RAISE EXCEPTION 'Informe nome e sobrenome.';
  END IF;
  UPDATE public.user_profiles SET first_name = v_first, last_name = v_last WHERE id = auth.uid();
END;
$function$;

CREATE FUNCTION social.name_of(p_user uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT coalesce(nullif(trim(concat_ws(' ', p.first_name, p.last_name)), ''), split_part(p.email, '@', 1))
  FROM public.user_profiles p WHERE p.id = p_user;
$function$;

-- Conta aprovada e com nome; devolve o id de quem chama.
CREATE FUNCTION social.caller() RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.user_profiles%rowtype;
BEGIN
  SELECT * INTO v FROM public.user_profiles WHERE id = auth.uid();
  IF v.id IS NULL OR v.status <> 'approved' THEN RAISE EXCEPTION 'Conta sem acesso.'; END IF;
  IF v.first_name IS NULL THEN RAISE EXCEPTION 'Informe seu nome antes de continuar.'; END IF;
  RETURN v.id;
END;
$function$;

-- ── Tabelas ──────────────────────────────────────────────────
CREATE TABLE public.friendships (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  requester_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  addressee_id uuid REFERENCES auth.users(id) ON DELETE CASCADE, -- nulo: ainda não há conta
  addressee_email text NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'declined', 'ended')),
  requester_hidden boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  responded_at timestamptz,
  accepted_at timestamptz, -- primeira aceitação: dá acesso ao histórico
  CHECK (requester_id <> addressee_id),
  UNIQUE (requester_id, addressee_email)
);
CREATE UNIQUE INDEX friendships_pair_idx ON public.friendships
  (least(requester_id, addressee_id), greatest(requester_id, addressee_id)) WHERE addressee_id IS NOT NULL;
CREATE INDEX friendships_addressee_idx ON public.friendships (addressee_id);
CREATE INDEX friendships_email_idx ON public.friendships (addressee_email) WHERE addressee_id IS NULL;

-- Chave pública de cada pessoa. A privada só existe aqui cifrada com a senha
-- das conversas, que nunca sai do aparelho.
CREATE TABLE public.chat_keys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  public_key text NOT NULL CHECK (public_key ~ '^[A-Za-z0-9+/]{43}=$'),
  wrapped_key text NOT NULL CHECK (char_length(wrapped_key) BETWEEN 60 AND 200),
  salt text NOT NULL CHECK (char_length(salt) BETWEEN 20 AND 64),
  iterations integer NOT NULL CHECK (iterations BETWEEN 100000 AND 5000000),
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX chat_keys_user_idx ON public.chat_keys (user_id, created_at DESC);

CREATE TABLE public.chat_messages (
  id uuid PRIMARY KEY, -- gerado no aparelho: reenviar não duplica
  friendship_id uuid NOT NULL REFERENCES public.friendships(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  sender_key_id uuid NOT NULL,
  recipient_key_id uuid NOT NULL,
  nonce text NOT NULL CHECK (nonce ~ '^[A-Za-z0-9+/]{16}$'),
  body text NOT NULL CHECK (char_length(body) BETWEEN 24 AND 12000), -- texto cifrado
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX chat_messages_friendship_idx ON public.chat_messages (friendship_id, created_at DESC, id);

CREATE TABLE public.chat_states (
  friendship_id uuid NOT NULL REFERENCES public.friendships(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  archived boolean NOT NULL DEFAULT false,
  cleared_at timestamptz,
  last_read_at timestamptz,
  PRIMARY KEY (friendship_id, user_id)
);

CREATE TABLE public.shares (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  friendship_id uuid NOT NULL REFERENCES public.friendships(id) ON DELETE CASCADE,
  owner_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  viewer_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('transaction', 'installment', 'fixed', 'card', 'receivable', 'report')),
  ref_id uuid,
  month date, -- só em relatório: limita a um mês; nulo = todos
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((kind = 'report') = (ref_id IS NULL)),
  CHECK (month IS NULL OR (kind = 'report' AND month = date_trunc('month', month::timestamp)::date))
);
CREATE UNIQUE INDEX shares_once_idx ON public.shares
  (friendship_id, owner_id, kind, coalesce(ref_id, '00000000-0000-0000-0000-000000000000'), coalesce(month, '0001-01-01'));
CREATE INDEX shares_ref_idx ON public.shares (ref_id);

ALTER TABLE public.friendships   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_keys     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.chat_states   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shares        ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.friendships, public.chat_keys, public.chat_messages, public.chat_states, public.shares
  FROM PUBLIC, anon, authenticated;

-- ── Acesso ───────────────────────────────────────────────────
-- Amizade de que quem chama participa; erro se não for dele.
CREATE FUNCTION social.mine(p_friendship uuid, p_accepted boolean DEFAULT false) RETURNS public.friendships
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v_uid uuid := social.caller(); v public.friendships%rowtype;
BEGIN
  SELECT * INTO v FROM public.friendships
    WHERE id = p_friendship AND v_uid IN (requester_id, addressee_id) FOR UPDATE;
  IF v.id IS NULL THEN RAISE EXCEPTION 'Amizade não encontrada.'; END IF;
  IF p_accepted AND v.status <> 'accepted' THEN RAISE EXCEPTION 'Vocês não são mais amigos.'; END IF;
  RETURN v;
END;
$function$;

CREATE FUNCTION social.other(f public.friendships) RETURNS uuid
LANGUAGE sql STABLE SET search_path = '' AS $function$
  SELECT CASE WHEN f.requester_id = auth.uid() THEN f.addressee_id ELSE f.requester_id END;
$function$;

-- Regra de leitura das mensagens (também usada pelo tempo real).
CREATE FUNCTION social.can_read(p_friendship uuid, p_at timestamptz) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT EXISTS (
    SELECT FROM public.friendships f
    JOIN public.user_profiles p ON p.id = auth.uid() AND p.status = 'approved'
    LEFT JOIN public.chat_states s ON s.friendship_id = f.id AND s.user_id = auth.uid()
    WHERE f.id = p_friendship AND f.accepted_at IS NOT NULL
      AND auth.uid() IN (f.requester_id, f.addressee_id)
      AND (s.cleared_at IS NULL OR p_at > s.cleared_at));
$function$;
GRANT SELECT ON public.chat_messages TO authenticated;
CREATE POLICY chat_messages_members ON public.chat_messages FOR SELECT TO authenticated
  USING (social.can_read(friendship_id, created_at));
ALTER PUBLICATION supabase_realtime ADD TABLE public.chat_messages;

-- ── Avisos no celular ────────────────────────────────────────
-- Só quem mandou e o tipo; o texto da mensagem nem existe aqui em claro.
CREATE FUNCTION social.notify(p_user uuid, p_title text, p_body text, p_tag text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
  IF p_user IS NULL OR NOT EXISTS (SELECT FROM public.push_subscriptions WHERE user_id = p_user) THEN RETURN; END IF;
  PERFORM net.http_post(
    url := 'https://cogmxnspkpqycygqlvwu.supabase.co/functions/v1/send-due-alerts?notify=1',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-cron-secret',
      (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'send_due_alerts_secret')),
    body := jsonb_build_object('user_id', p_user, 'title', p_title, 'body', p_body, 'tag', p_tag, 'open', 'amigos'),
    timeout_milliseconds := 20000);
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Aviso não enviado: %', SQLSTATE; -- nunca impede a ação principal
END;
$function$;

-- ── Amizade ──────────────────────────────────────────────────
CREATE FUNCTION social.accept(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.friendships%rowtype;
BEGIN
  UPDATE public.friendships SET status = 'accepted', responded_at = now(),
      accepted_at = coalesce(accepted_at, now()), requester_hidden = false
    WHERE id = p_id RETURNING * INTO v;
  INSERT INTO public.chat_states (friendship_id, user_id)
    VALUES (v.id, v.requester_id), (v.id, v.addressee_id) ON CONFLICT DO NOTHING;
  PERFORM social.notify(v.requester_id, social.name_of(v.addressee_id), 'Aceitou seu pedido de amizade.', 'friend-' || v.id);
END;
$function$;

-- A resposta é igual exista ou não a conta, para não revelar quem usa o app.
-- Só a recusa aparece para quem pediu.
CREATE FUNCTION public.social_request(p_email text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v_uid uuid := social.caller();
  v_email text := lower(trim(coalesce(p_email, '')));
  v_target uuid; v public.friendships%rowtype; v_id uuid;
BEGIN
  IF char_length(v_email) > 254 OR v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' THEN RAISE EXCEPTION 'Email inválido.'; END IF;
  IF v_email = (SELECT lower(email) FROM public.user_profiles WHERE id = v_uid) THEN
    RAISE EXCEPTION 'Este é o seu próprio email.';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('social_request', 0));
  IF (SELECT count(*) FROM public.friendships WHERE requester_id = v_uid AND created_at > now() - interval '1 day') >= 20 THEN
    RAISE EXCEPTION 'Muitos pedidos hoje. Tente de novo amanhã.';
  END IF;
  SELECT id INTO v_target FROM public.user_profiles WHERE lower(email) = v_email LIMIT 1;
  SELECT * INTO v FROM public.friendships f
    WHERE (f.requester_id = v_uid AND (f.addressee_email = v_email OR f.addressee_id = v_target))
       OR (f.addressee_id = v_uid AND f.requester_id = v_target) LIMIT 1 FOR UPDATE;

  IF v.id IS NULL THEN
    INSERT INTO public.friendships (requester_id, addressee_id, addressee_email)
      VALUES (v_uid, v_target, v_email) RETURNING id INTO v_id;
  ELSIF v.status = 'accepted' THEN
    RAISE EXCEPTION 'Vocês já são amigos.';
  ELSIF v.status = 'pending' AND v.addressee_id = v_uid THEN
    PERFORM social.accept(v.id); -- os dois pediram: já são amigos
    RETURN;
  ELSIF v.requester_id = v_uid AND v.status = 'pending' THEN
    RETURN; -- já pedido: não avisa a outra pessoa de novo
  ELSIF v.requester_id = v_uid AND v.status = 'declined' AND v.responded_at > now() - interval '7 days' THEN
    RAISE EXCEPTION 'Este pedido foi recusado. Você pode tentar de novo a partir de %.',
      to_char((v.responded_at + interval '7 days') AT TIME ZONE 'America/Sao_Paulo', 'DD/MM "às" HH24:MI');
  ELSE
    UPDATE public.friendships SET requester_id = v_uid, addressee_id = v_target, addressee_email = v_email,
        status = 'pending', requester_hidden = false, created_at = now(), responded_at = NULL
      WHERE id = v.id RETURNING id INTO v_id;
  END IF;
  PERFORM social.notify(v_target, social.name_of(v_uid), 'Quer ser seu amigo no app de finanças.', 'friend-' || v_id);
END;
$function$;

CREATE FUNCTION public.social_respond(p_id uuid, p_accept boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.friendships%rowtype := social.mine(p_id);
BEGIN
  IF v.status <> 'pending' OR v.addressee_id <> auth.uid() OR p_accept IS NULL THEN
    RAISE EXCEPTION 'Este pedido já foi respondido ou cancelado.';
  END IF;
  IF p_accept THEN PERFORM social.accept(v.id);
  ELSE UPDATE public.friendships SET status = 'declined', responded_at = now() WHERE id = v.id;
  END IF;
END;
$function$;

CREATE FUNCTION public.social_cancel(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.friendships%rowtype := social.mine(p_id);
BEGIN
  IF v.requester_id <> auth.uid() OR v.status NOT IN ('pending', 'declined') THEN
    RAISE EXCEPTION 'Este pedido já foi respondido.';
  END IF;
  IF v.accepted_at IS NOT NULL THEN -- já foram amigos: o histórico fica
    UPDATE public.friendships SET status = 'ended' WHERE id = v.id;
  ELSIF v.status = 'pending' THEN DELETE FROM public.friendships WHERE id = v.id;
  ELSE UPDATE public.friendships SET requester_hidden = true WHERE id = v.id;
  END IF;
END;
$function$;

CREATE FUNCTION public.social_unfriend(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.friendships%rowtype := social.mine(p_id, true);
BEGIN
  UPDATE public.friendships SET status = 'ended', responded_at = now() WHERE id = v.id;
  DELETE FROM public.shares WHERE friendship_id = v.id;
END;
$function$;

-- Conta criada depois do pedido: o convite passa a apontar para ela.
CREATE FUNCTION social.link_new_profile() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
BEGIN
  UPDATE public.friendships SET addressee_id = NEW.id
    WHERE addressee_id IS NULL AND addressee_email = lower(NEW.email) AND requester_id <> NEW.id;
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'Pedidos de amizade não vinculados: %', SQLSTATE; -- não impede o cadastro
  RETURN NEW;
END;
$function$;
CREATE TRIGGER social_link_new_profile AFTER INSERT ON public.user_profiles
  FOR EACH ROW EXECUTE FUNCTION social.link_new_profile();

-- ── Chaves ───────────────────────────────────────────────────
CREATE FUNCTION public.social_my_key() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT to_jsonb(k) FROM public.chat_keys k WHERE k.user_id = auth.uid() ORDER BY k.created_at DESC LIMIT 1;
$function$;

CREATE FUNCTION public.social_set_key(p_public text, p_wrapped text, p_salt text, p_iterations integer,
  p_replace uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v_uid uuid := social.caller(); v_current uuid; v_id uuid;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('social_key' || v_uid::text, 0));
  SELECT id INTO v_current FROM public.chat_keys WHERE user_id = v_uid ORDER BY created_at DESC LIMIT 1;
  IF v_current IS DISTINCT FROM p_replace THEN
    RAISE EXCEPTION 'As conversas já foram ativadas em outro aparelho. Abra a aba de novo.';
  END IF;
  INSERT INTO public.chat_keys (user_id, public_key, wrapped_key, salt, iterations)
    VALUES (v_uid, p_public, p_wrapped, p_salt, p_iterations) RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

-- ── Conversas ────────────────────────────────────────────────
CREATE FUNCTION public.social_overview() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v_uid uuid := social.caller();
BEGIN
  RETURN (SELECT coalesce(jsonb_agg(x.row ORDER BY x.at DESC), '[]'::jsonb) FROM (
    SELECT coalesce(last.created_at, f.responded_at, f.created_at) AS at, jsonb_build_object(
      'id', f.id,
      -- Para quem recusou voltar a ser amigo, a conversa antiga segue encerrada.
      'status', CASE WHEN f.status = 'declined' AND f.addressee_id = v_uid THEN 'ended' ELSE f.status END,
      'incoming', f.addressee_id = v_uid,
      'peer_id', CASE WHEN f.accepted_at IS NOT NULL THEN o.id END,
      'name', CASE WHEN f.accepted_at IS NOT NULL OR f.addressee_id = v_uid THEN social.name_of(o.id) END,
      'email', CASE WHEN f.addressee_id = v_uid THEN (SELECT email FROM public.user_profiles WHERE id = f.requester_id)
        ELSE f.addressee_email END,
      'created_at', f.created_at,
      'archived', coalesce(s.archived, false),
      'unread', (SELECT count(*) FROM public.chat_messages m WHERE m.friendship_id = f.id AND m.sender_id <> v_uid
        AND m.created_at > greatest(coalesce(s.last_read_at, '-infinity'), coalesce(s.cleared_at, '-infinity'))),
      'last', to_jsonb(last),
      'keys', CASE WHEN f.accepted_at IS NOT NULL THEN (SELECT coalesce(jsonb_agg(jsonb_build_object(
          'id', k.id, 'user_id', k.user_id, 'public_key', k.public_key) ORDER BY k.created_at), '[]'::jsonb)
        FROM public.chat_keys k WHERE k.user_id IN (f.requester_id, f.addressee_id)) END
    ) AS row
    FROM public.friendships f
    CROSS JOIN LATERAL (SELECT CASE WHEN f.requester_id = v_uid THEN f.addressee_id ELSE f.requester_id END AS id) o
    LEFT JOIN public.chat_states s ON s.friendship_id = f.id AND s.user_id = v_uid
    LEFT JOIN LATERAL (SELECT m.* FROM public.chat_messages m WHERE f.accepted_at IS NOT NULL AND m.friendship_id = f.id
      AND m.created_at > coalesce(s.cleared_at, '-infinity') ORDER BY m.created_at DESC LIMIT 1) last ON true
    WHERE (f.requester_id = v_uid AND NOT f.requester_hidden)
       OR (f.addressee_id = v_uid AND (f.status <> 'declined' OR f.accepted_at IS NOT NULL))
  ) x);
END;
$function$;

-- Pedidos recebidos + mensagens não lidas, para o contador da aba.
CREATE FUNCTION public.social_badge() RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT ((SELECT count(*) FROM public.friendships WHERE addressee_id = auth.uid() AND status = 'pending')
    + (SELECT count(*) FROM public.chat_states s JOIN public.friendships f ON f.id = s.friendship_id
        JOIN public.chat_messages m ON m.friendship_id = s.friendship_id
        WHERE s.user_id = auth.uid() AND NOT s.archived AND f.accepted_at IS NOT NULL AND m.sender_id <> s.user_id
          AND m.created_at > greatest(coalesce(s.last_read_at, '-infinity'), coalesce(s.cleared_at, '-infinity'))))::integer;
$function$;

CREATE FUNCTION public.social_send(p_id uuid, p_friendship uuid, p_sender_key uuid, p_recipient_key uuid,
  p_nonce text, p_body text) RETURNS timestamptz
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v public.friendships%rowtype := social.mine(p_friendship, true); -- a trava ordena as mensagens
  v_uid uuid := auth.uid(); v_other uuid := social.other(v); v_at timestamptz;
BEGIN
  SELECT created_at INTO v_at FROM public.chat_messages
    WHERE id = p_id AND friendship_id = v.id AND sender_id = v_uid;
  IF FOUND THEN RETURN v_at; END IF;
  IF p_sender_key IS DISTINCT FROM (SELECT id FROM public.chat_keys WHERE user_id = v_uid ORDER BY created_at DESC LIMIT 1)
     OR p_recipient_key IS DISTINCT FROM (SELECT id FROM public.chat_keys WHERE user_id = v_other ORDER BY created_at DESC LIMIT 1) THEN
    RAISE EXCEPTION 'chat_key_changed';
  END IF;
  IF (SELECT count(*) FROM public.chat_messages WHERE sender_id = v_uid AND created_at > now() - interval '1 minute') >= 60 THEN
    RAISE EXCEPTION 'Muitas mensagens em pouco tempo. Espere um instante.';
  END IF;
  INSERT INTO public.chat_messages (id, friendship_id, sender_id, sender_key_id, recipient_key_id, nonce, body)
    VALUES (p_id, v.id, v_uid, p_sender_key, p_recipient_key, p_nonce, p_body) RETURNING created_at INTO v_at;
  UPDATE public.chat_states SET last_read_at = v_at WHERE friendship_id = v.id AND user_id = v_uid;
  PERFORM social.notify(v_other, social.name_of(v_uid), 'Nova mensagem', 'chat-' || v.id);
  RETURN v_at;
END;
$function$;

CREATE FUNCTION public.social_mark_read(p_friendship uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $function$
  UPDATE public.chat_states SET last_read_at = clock_timestamp()
    WHERE friendship_id = p_friendship AND user_id = auth.uid();
$function$;

CREATE FUNCTION public.social_archive(p_friendship uuid, p_archived boolean) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $function$
  UPDATE public.chat_states SET archived = coalesce(p_archived, false)
    WHERE friendship_id = p_friendship AND user_id = auth.uid();
$function$;

-- Excluir vale só para quem excluiu. O que os dois já excluíram sai do banco.
CREATE FUNCTION public.social_clear(p_friendship uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.friendships%rowtype := social.mine(p_friendship); v_both timestamptz;
BEGIN
  UPDATE public.chat_states SET cleared_at = clock_timestamp(), archived = false
    WHERE friendship_id = v.id AND user_id = auth.uid();
  SELECT CASE WHEN count(cleared_at) = 2 THEN min(cleared_at) END INTO v_both
    FROM public.chat_states WHERE friendship_id = v.id;
  DELETE FROM public.chat_messages WHERE friendship_id = v.id AND created_at <= v_both;
END;
$function$;

-- ── Compartilhamento ─────────────────────────────────────────
CREATE FUNCTION social.share_title(s public.shares) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT CASE s.kind
    WHEN 'transaction' THEN (SELECT coalesce(nullif(description, ''), 'Lançamento') FROM public.transactions WHERE id = s.ref_id AND user_id = s.owner_id)
    WHEN 'installment' THEN (SELECT description FROM public.installments WHERE id = s.ref_id AND user_id = s.owner_id)
    WHEN 'fixed' THEN (SELECT description FROM public.fixed_expenses WHERE id = s.ref_id AND user_id = s.owner_id)
    WHEN 'card' THEN (SELECT name FROM public.credit_cards WHERE id = s.ref_id AND user_id = s.owner_id)
    WHEN 'receivable' THEN (SELECT description FROM public.receivables WHERE id = s.ref_id AND user_id = s.owner_id)
    ELSE 'Relatório completo' END;
$function$;

CREATE FUNCTION public.social_share(p_friendship uuid, p_kind text, p_ref uuid DEFAULT NULL, p_month date DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.friendships%rowtype := social.mine(p_friendship, true); s public.shares%rowtype;
BEGIN
  s.id := gen_random_uuid(); s.friendship_id := v.id; s.owner_id := auth.uid(); s.viewer_id := social.other(v);
  s.kind := p_kind; s.ref_id := p_ref; s.month := date_trunc('month', p_month::timestamp)::date; s.created_at := now();
  IF social.share_title(s) IS NULL THEN RAISE EXCEPTION 'Este item não existe mais.'; END IF;
  IF (SELECT count(*) FROM public.shares WHERE friendship_id = v.id AND owner_id = s.owner_id) >= 200 THEN
    RAISE EXCEPTION 'Limite de itens compartilhados atingido.';
  END IF;
  INSERT INTO public.shares SELECT s.* ON CONFLICT DO NOTHING;
  IF FOUND THEN
    PERFORM social.notify(s.viewer_id, social.name_of(s.owner_id), 'Compartilhou algo com você.', 'share-' || v.id);
  END IF;
END;
$function$;

-- Quem compartilhou revoga; quem recebeu pode tirar da própria lista.
CREATE FUNCTION public.social_unshare(p_id uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $function$
  DELETE FROM public.shares WHERE id = p_id AND auth.uid() IN (owner_id, viewer_id);
$function$;

CREATE FUNCTION public.social_shares(p_friendship uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v public.friendships%rowtype := social.mine(p_friendship, true);
BEGIN
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'mine', s.owner_id = auth.uid(), 'kind', s.kind,
      'month', s.month, 'title', social.share_title(s), 'created_at', s.created_at) ORDER BY s.created_at DESC), '[]'::jsonb)
    FROM public.shares s WHERE s.friendship_id = v.id);
END;
$function$;

CREATE FUNCTION social.items(p_owner uuid, p_from date, p_before date, p_card uuid, p_installment uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT coalesce(jsonb_agg(jsonb_build_object('description', coalesce(nullif(t.description, ''), 'Lançamento'),
      'date', t.date, 'amount', t.amount, 'type', t.type, 'is_paid', t.is_paid, 'category', c.name, 'card', k.name)
      ORDER BY t.date DESC, t.created_at DESC), '[]'::jsonb)
  FROM public.transactions t
  LEFT JOIN public.categories c ON c.id = t.category_id
  LEFT JOIN public.credit_cards k ON k.id = t.credit_card_id
  WHERE t.user_id = p_owner
    AND (p_from IS NULL OR t.date >= p_from) AND (p_before IS NULL OR t.date < p_before)
    AND (p_card IS NULL OR t.credit_card_id = p_card)
    AND (p_installment IS NULL OR t.installment_id = p_installment);
$function$;

-- Dados atuais do item, montados campo a campo: nada além do compartilhado.
CREATE FUNCTION public.social_view(p_share uuid, p_month date DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE
  v_uid uuid := social.caller(); s public.shares%rowtype;
  v_from date; v_before date; v_data jsonb;
BEGIN
  SELECT x.* INTO s FROM public.shares x JOIN public.friendships f ON f.id = x.friendship_id AND f.status = 'accepted'
    WHERE x.id = p_share AND v_uid IN (x.owner_id, x.viewer_id);
  IF s.id IS NULL THEN RAISE EXCEPTION 'Este item não está mais compartilhado com você.'; END IF;
  IF s.kind IN ('card', 'report') THEN
    v_from := least(coalesce(s.month, date_trunc('month', p_month::timestamp)::date,
      date_trunc('month', now() AT TIME ZONE 'America/Sao_Paulo')::date), public.finops_fixed_horizon());
    v_before := (v_from + interval '1 month')::date;
  END IF;

  IF s.kind = 'transaction' THEN
    SELECT jsonb_build_object('amount', t.amount, 'type', t.type, 'date', t.date, 'is_paid', t.is_paid, 'category', c.name, 'card', k.name)
      INTO v_data FROM public.transactions t LEFT JOIN public.categories c ON c.id = t.category_id
      LEFT JOIN public.credit_cards k ON k.id = t.credit_card_id WHERE t.id = s.ref_id AND t.user_id = s.owner_id;
  ELSIF s.kind = 'installment' THEN
    SELECT jsonb_build_object('total', i.total_amount, 'amount', i.installment_amount, 'count', i.total_parcelas,
        'category', c.name, 'closed', i.closed_at IS NOT NULL, 'items', social.items(s.owner_id, NULL, NULL, NULL, i.id))
      INTO v_data FROM public.installments i LEFT JOIN public.categories c ON c.id = i.category_id
      WHERE i.id = s.ref_id AND i.user_id = s.owner_id;
  ELSIF s.kind = 'fixed' THEN
    SELECT jsonb_build_object('amount', x.amount, 'type', x.type, 'due_day', x.due_day, 'active', x.active, 'category', c.name, 'card', k.name)
      INTO v_data FROM public.fixed_expenses x LEFT JOIN public.categories c ON c.id = x.category_id
      LEFT JOIN public.credit_cards k ON k.id = x.credit_card_id WHERE x.id = s.ref_id AND x.user_id = s.owner_id;
  ELSIF s.kind = 'receivable' THEN
    SELECT jsonb_build_object('amount', r.amount, 'type', r.type, 'date', r.due_date, 'settled', r.status = 'settled',
        'person', r.person_name, 'category', c.name)
      INTO v_data FROM public.receivables r LEFT JOIN public.categories c ON c.id = r.category_id
      WHERE r.id = s.ref_id AND r.user_id = s.owner_id;
  ELSIF s.kind = 'card' THEN
    SELECT jsonb_build_object('closing_day', k.closing_day, 'billing_day', k.billing_day,
        'items', social.items(s.owner_id, v_from, v_before, k.id, NULL))
      INTO v_data FROM public.credit_cards k WHERE k.id = s.ref_id AND k.user_id = s.owner_id;
  ELSE
    v_data := jsonb_build_object('items', social.items(s.owner_id, v_from, v_before, NULL, NULL));
  END IF;
  IF v_data IS NULL THEN RAISE EXCEPTION 'Este item foi alterado ou excluído por quem compartilhou.'; END IF;
  RETURN v_data || jsonb_build_object('kind', s.kind, 'title', social.share_title(s), 'owner', social.name_of(s.owner_id),
    'month', v_from, 'navigable', s.kind = 'card' OR (s.kind = 'report' AND s.month IS NULL));
END;
$function$;

-- Editar um fixo cria uma nova versão dele; o compartilhamento a acompanha.
CREATE FUNCTION social.follow_fixed(p_old uuid, p_new uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $function$
  UPDATE public.shares SET ref_id = p_new WHERE kind = 'fixed' AND ref_id = p_old AND owner_id = auth.uid()
    AND EXISTS (SELECT FROM public.fixed_expenses WHERE id = p_new AND user_id = auth.uid());
$function$;
DO $do$
DECLARE v_def text := pg_get_functiondef('public.finops_change_fixed(uuid,date,boolean,text,numeric,uuid,integer,uuid,boolean)'::regprocedure); v_new text;
BEGIN
  v_new := regexp_replace(v_def, 'returning id into v_new;', E'returning id into v_new;\n    perform social.follow_fixed(p_id, v_new);', 'i');
  IF v_new = v_def THEN RAISE EXCEPTION 'finops_change_fixed inesperada'; END IF;
  EXECUTE v_new;
END;
$do$;

-- ── Permissões ───────────────────────────────────────────────
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA social FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION social.can_read(uuid, timestamptz), social.follow_fixed(uuid, uuid) TO authenticated;
DO $do$
DECLARE f regprocedure;
BEGIN
  FOR f IN SELECT p.oid::regprocedure FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname LIKE 'social\_%' LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END;
$do$;

NOTIFY pgrst, 'reload schema';
