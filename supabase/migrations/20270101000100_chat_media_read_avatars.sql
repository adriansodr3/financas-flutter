-- Conversas: foto de perfil dos amigos, confirmação de leitura, fotos e áudios.

-- ── Foto de perfil ───────────────────────────────────────────
-- Só amigos atuais veem; desfeita a amizade, o acesso acaba.
CREATE FUNCTION social.is_friend(p_user text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT EXISTS (
    SELECT FROM public.friendships f
    JOIN public.user_profiles p ON p.id = auth.uid() AND p.status = 'approved'
    WHERE f.status = 'accepted' AND auth.uid() IN (f.requester_id, f.addressee_id)
      AND p_user = social.other(f)::text);
$function$;
CREATE POLICY avatars_read_friends ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'avatars' AND social.is_friend((storage.foldername(name))[1]));

-- ── Confirmação de leitura ───────────────────────────────────
CREATE FUNCTION public.social_peer_read(p_friendship uuid) RETURNS timestamptz
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT s.last_read_at FROM public.friendships f
  JOIN public.user_profiles p ON p.id = auth.uid() AND p.status = 'approved'
  JOIN public.chat_states s ON s.friendship_id = f.id AND s.user_id = social.other(f)
  WHERE f.id = p_friendship AND f.status = 'accepted' AND auth.uid() IN (f.requester_id, f.addressee_id);
$function$;
REVOKE ALL ON FUNCTION public.social_peer_read(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.social_peer_read(uuid) TO authenticated;

-- A lista passa a trazer a versão da foto do amigo e até quando ele leu.
DO $do$
DECLARE v_def text := pg_get_functiondef('public.social_overview()'::regprocedure); v_new text;
BEGIN
  v_new := replace(v_def, $a$      'last', to_jsonb(last),$a$, $b$      'last', to_jsonb(last),
      'avatar', CASE WHEN f.status = 'accepted' THEN (SELECT extract(epoch FROM o2.updated_at)::bigint::text
        FROM storage.objects o2 WHERE o2.bucket_id = 'avatars' AND o2.name = o.id || '/avatar') END,
      'peer_read_at', CASE WHEN f.status = 'accepted' THEN (SELECT s2.last_read_at
        FROM public.chat_states s2 WHERE s2.friendship_id = f.id AND s2.user_id = o.id) END,$b$);
  IF v_new = v_def THEN RAISE EXCEPTION 'social_overview inesperada'; END IF;
  EXECUTE v_new;
END;
$do$;

-- ── Fotos e áudios ───────────────────────────────────────────
-- O arquivo já chega cifrado do aparelho; a chave vai dentro da mensagem, que
-- também é cifrada. Nome: <amizade>/<mensagem>.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('chat-media', 'chat-media', false, 10485760, ARRAY['application/octet-stream'])
ON CONFLICT (id) DO UPDATE SET public = false,
  file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- Ler segue a regra das mensagens. Enviar exige amizade atual e espaço livre
-- (150 MB por pessoa). Não há política de troca nem de exclusão.
CREATE FUNCTION social.media_access(p_name text, p_at timestamptz, p_send boolean) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v_friendship uuid;
BEGIN
  IF p_name !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' THEN
    RETURN false;
  END IF;
  v_friendship := split_part(p_name, '/', 1)::uuid;
  IF NOT p_send THEN RETURN social.can_read(v_friendship, p_at); END IF;
  RETURN EXISTS (
      SELECT FROM public.friendships f
      JOIN public.user_profiles p ON p.id = auth.uid() AND p.status = 'approved'
      WHERE f.id = v_friendship AND f.status = 'accepted' AND auth.uid() IN (f.requester_id, f.addressee_id))
    AND (SELECT coalesce(sum((o.metadata->>'size')::bigint), 0) FROM storage.objects o
         WHERE o.bucket_id = 'chat-media' AND o.owner_id = auth.uid()::text) < 157286400;
END;
$function$;
CREATE POLICY chat_media_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'chat-media' AND social.media_access(name, created_at, false));
CREATE POLICY chat_media_send ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'chat-media' AND social.media_access(name, NULL, true));

REVOKE ALL ON FUNCTION social.is_friend(text), social.media_access(text, timestamptz, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION social.is_friend(text), social.media_access(text, timestamptz, boolean) TO authenticated;

-- Arquivos sem mensagem: envio interrompido, ou conversa que os dois já
-- excluíram. A limpeza diária os apaga.
CREATE FUNCTION public.finops_orphan_chat_media() RETURNS SETOF text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT o.name FROM storage.objects o
  WHERE o.bucket_id = 'chat-media' AND o.created_at < now() - interval '1 hour'
    AND NOT EXISTS (SELECT FROM public.chat_messages m WHERE m.friendship_id || '/' || m.id = o.name)
  ORDER BY o.created_at LIMIT 500;
$function$;
REVOKE ALL ON FUNCTION public.finops_orphan_chat_media() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finops_orphan_chat_media() TO service_role;

NOTIFY pgrst, 'reload schema';
