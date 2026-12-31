-- Foto de perfil: bucket privado. O app só lê a própria; quem grava e apaga é
-- a função "receipts", depois de validar a imagem.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('avatars', 'avatars', false, 2097152, ARRAY['image/jpeg', 'image/png'])
ON CONFLICT (id) DO UPDATE SET public = false,
  file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
CREATE POLICY avatars_read_own ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'avatars' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

-- Fotos de contas excluídas; a limpeza diária as apaga.
CREATE FUNCTION public.finops_orphan_avatars() RETURNS SETOF text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
  SELECT o.name FROM storage.objects o
  WHERE o.bucket_id = 'avatars' AND o.created_at < now() - interval '1 hour'
    AND NOT EXISTS (SELECT FROM auth.users u WHERE u.id::text = (storage.foldername(o.name))[1])
  ORDER BY o.created_at LIMIT 500;
$function$;
REVOKE ALL ON FUNCTION public.finops_orphan_avatars() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.finops_orphan_avatars() TO service_role;
NOTIFY pgrst, 'reload schema';
