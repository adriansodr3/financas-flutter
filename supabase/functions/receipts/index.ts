import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { inflate } from './inflate.ts'
import { InvalidFile, MAX_BYTES, validateFile } from './validate_file.ts'

const url = Deno.env.get('SUPABASE_URL')!
const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!)
const BUCKET = 'receipts'
const AVATARS = 'avatars'
const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i

const cors = {
  'Access-Control-Allow-Origin': 'https://adriansodr3.github.io',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-file-name, x-client-info',
  'Access-Control-Allow-Methods': 'POST, DELETE, OPTIONS',
  'Vary': 'Origin',
}
const reply = (status: number, body: Record<string, unknown>) =>
  Response.json(body, { status, headers: cors })
const fail = (status: number, error: string) => reply(status, { error })

const LIMITS: Record<string, [number, string]> = {
  receipt_expense_not_found: [404, 'Despesa não encontrada. Atualize a tela e tente de novo.'],
  receipt_limit_per_expense: [409, 'Cada despesa aceita até 5 comprovantes.'],
  receipt_storage_full: [409, 'Seu espaço para comprovantes acabou (200 MB). Apague algum antigo.'],
}

/** Lê o corpo sem passar do limite, mesmo que o tamanho informado seja falso. */
async function readBody(req: Request): Promise<Uint8Array> {
  const tooBig = () => new InvalidFile('O arquivo passa do limite de 5 MB.')
  if (Number(req.headers.get('content-length') ?? 0) > MAX_BYTES) throw tooBig()
  const parts: Uint8Array[] = []
  let size = 0
  if (req.body) {
    for await (const part of req.body) {
      size += part.length
      if (size > MAX_BYTES) throw tooBig()
      parts.push(part)
    }
  }
  const bytes = new Uint8Array(size)
  let at = 0
  for (const part of parts) {
    bytes.set(part, at)
    at += part.length
  }
  return bytes
}

async function purge(req: Request) {
  const secret = req.headers.get('x-cron-secret')
  if (!secret) return fail(401, 'Não autorizado.')
  const { data: allowed } = await admin.rpc('finops_check_cron_secret', { p_secret: secret })
  if (allowed !== true) return fail(401, 'Não autorizado.')
  let removed = 0
  for (const [bucket, orphans] of [[BUCKET, 'finops_orphan_receipts'], [AVATARS, 'finops_orphan_avatars'],
    ['chat-media', 'finops_orphan_chat_media']]) {
    const { data: paths, error } = await admin.rpc(orphans)
    if (error) return fail(500, 'Limpeza indisponível.')
    if (!paths.length) continue
    const { error: removal } = await admin.storage.from(bucket).remove(paths)
    if (removal) return fail(500, 'Limpeza incompleta.')
    removed += paths.length
  }
  return reply(200, { ok: true, removed })
}

/** Nome original do arquivo; se vier inválido, cai na validação de extensão. */
function fileName(req: Request): string {
  try {
    return decodeURIComponent(req.headers.get('x-file-name') ?? '')
  } catch (_) {
    return ''
  }
}

async function saveAvatar(req: Request, userId: string) {
  const file = validateFile(await readBody(req), fileName(req), inflate)
  if (!file.mime.startsWith('image/')) throw new InvalidFile('A foto de perfil precisa ser JPG ou PNG.')
  if (file.bytes.length > 2 * 1024 * 1024) throw new InvalidFile('A foto passa do limite de 2 MB.')
  const { error } = await admin.storage.from(AVATARS)
    .upload(`${userId}/avatar`, file.bytes, { contentType: file.mime, upsert: true, cacheControl: '0' })
  if (error) {
    console.error('Avatar upload failed', error.name)
    return fail(502, 'Não foi possível guardar a foto. Tente de novo.')
  }
  return reply(201, { ok: true })
}

async function removeAvatar(userId: string) {
  const { error } = await admin.storage.from(AVATARS).remove([`${userId}/avatar`])
  return error ? fail(502, 'Não foi possível remover a foto. Tente de novo.') : reply(200, { ok: true })
}

async function upload(req: Request, userId: string, transactionId: string) {
  // Confere antes de ler o arquivo; o banco confere de novo ao gravar.
  const { data: expense } = await admin.from('transactions').select('id')
    .eq('id', transactionId).eq('user_id', userId).eq('type', 'expense').maybeSingle()
  if (!expense) return fail(...LIMITS.receipt_expense_not_found)

  const file = validateFile(await readBody(req), fileName(req), inflate)

  // O nome no armazenamento é sorteado; o original só serve para exibir.
  const path = `${userId}/${transactionId}/${crypto.randomUUID()}.${file.extension}`
  const { error: storing } = await admin.storage.from(BUCKET)
    .upload(path, file.bytes, { contentType: file.mime, upsert: false, cacheControl: '0' })
  if (storing) {
    console.error('Receipt upload failed', storing.name)
    return fail(502, 'Não foi possível guardar o arquivo. Tente de novo.')
  }
  const { data: receipt, error } = await admin.from('receipts').insert({
    user_id: userId, transaction_id: transactionId, path,
    file_name: file.name, mime_type: file.mime, size_bytes: file.bytes.length,
  }).select('id').single()
  if (error) {
    await admin.storage.from(BUCKET).remove([path])
    if (LIMITS[error.message]) return fail(...LIMITS[error.message])
    console.error('Receipt insert failed', error.code)
    return fail(500, 'Não foi possível salvar o comprovante. Tente de novo.')
  }
  return reply(201, { id: receipt.id })
}

async function remove(userId: string, id: string) {
  const { data, error } = await admin.from('receipts').delete()
    .eq('id', id).eq('user_id', userId).select('path')
  if (error) return fail(500, 'Não foi possível apagar o comprovante. Tente de novo.')
  if (!data.length) return fail(404, 'Comprovante não encontrado.')
  // Se falhar aqui, a limpeza diária remove o arquivo.
  await admin.storage.from(BUCKET).remove(data.map((row) => row.path))
  return reply(200, { ok: true })
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors })
  const query = new URL(req.url).searchParams
  try {
    if (req.method === 'POST' && query.has('purge')) return await purge(req)

    const token = /^Bearer (.+)$/.exec(req.headers.get('authorization') ?? '')?.[1]
    if (!token) return fail(401, 'Sua sessão expirou. Entre de novo.')
    const { data: { user } } = await admin.auth.getUser(token)
    if (!user) return fail(401, 'Sua sessão expirou. Entre de novo.')
    const { data: profile } = await admin.from('user_profiles')
      .select('status').eq('id', user.id).maybeSingle()
    if (profile?.status !== 'approved') return fail(403, 'Conta ainda não aprovada.')

    if (query.has('avatar')) {
      if (req.method === 'POST') return await saveAvatar(req, user.id)
      if (req.method === 'DELETE') return await removeAvatar(user.id)
    }
    const transactionId = query.get('transaction_id') ?? ''
    if (req.method === 'POST' && UUID.test(transactionId)) return await upload(req, user.id, transactionId)
    const id = query.get('id') ?? ''
    if (req.method === 'DELETE' && UUID.test(id)) return await remove(user.id, id)
    return fail(400, 'Pedido inválido.')
  } catch (error) {
    if (error instanceof InvalidFile) return fail(422, error.message)
    console.error('Receipts failed', (error as Error).name)
    return fail(500, 'Algo deu errado. Tente de novo.')
  }
})
