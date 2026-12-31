// Web Push: payload em aes128gcm (RFC 8291/8188) e autenticação VAPID (RFC 8292).

type Bytes = Uint8Array<ArrayBuffer>
export type VapidKeys = { publicKey: string; privateKey: string; subject: string }
export type PushTarget = { endpoint: string; p256dh: string; auth: string }

const utf8 = (text: string) => new TextEncoder().encode(text) as Bytes

export function fromBase64Url(value: string): Bytes {
  const base64 = value.replace(/-/g, '+').replace(/_/g, '/').replace(/=+$/, '')
  const raw = atob(base64 + '='.repeat((4 - (base64.length % 4)) % 4))
  return Uint8Array.from(raw, (c) => c.charCodeAt(0)) as Bytes
}

export function toBase64Url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes))
    .replace(/=/g, '').replace(/\+/g, '-').replace(/\//g, '_')
}

function concat(...parts: Uint8Array[]): Bytes {
  const out = new Uint8Array(parts.reduce((size, part) => size + part.length, 0))
  let offset = 0
  for (const part of parts) {
    out.set(part, offset)
    offset += part.length
  }
  return out as Bytes
}

async function hkdf(salt: Bytes, ikm: Bytes, info: Bytes, length: number): Promise<Bytes> {
  const key = await crypto.subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits'])
  return new Uint8Array(await crypto.subtle.deriveBits(
    { name: 'HKDF', hash: 'SHA-256', salt, info }, key, length * 8)) as Bytes
}

/** `fixed` existe só para reproduzir o vetor de teste da RFC. */
export async function encryptPayload(
  payload: string, p256dh: string, auth: string,
  fixed?: { salt: Bytes; keys: CryptoKeyPair },
): Promise<Bytes> {
  const receiverPublic = fromBase64Url(p256dh)
  const receiverKey = await crypto.subtle.importKey(
    'raw', receiverPublic, { name: 'ECDH', namedCurve: 'P-256' }, false, [])
  const keys = fixed?.keys ?? await crypto.subtle.generateKey(
    { name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']) as CryptoKeyPair
  const salt = fixed?.salt ?? crypto.getRandomValues(new Uint8Array(16)) as Bytes
  const senderPublic = new Uint8Array(await crypto.subtle.exportKey('raw', keys.publicKey)) as Bytes
  const shared = new Uint8Array(await crypto.subtle.deriveBits(
    { name: 'ECDH', public: receiverKey }, keys.privateKey, 256)) as Bytes

  // A chave de quem recebe vem antes da chave de quem envia.
  const ikm = await hkdf(fromBase64Url(auth), shared,
    concat(utf8('WebPush: info\0'), receiverPublic, senderPublic), 32)
  const cek = await hkdf(salt, ikm, utf8('Content-Encoding: aes128gcm\0'), 16)
  const nonce = await hkdf(salt, ikm, utf8('Content-Encoding: nonce\0'), 12)

  const aes = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt'])
  const body = new Uint8Array(await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv: nonce }, aes, concat(utf8(payload), new Uint8Array([2]))))
  const recordSize = new Uint8Array([0, 0, 0x10, 0]) // 4096
  return concat(salt, recordSize, new Uint8Array([senderPublic.length]), senderPublic, body)
}

export async function vapidAuthorization(
  endpoint: string, keys: VapidKeys, now = Date.now(),
): Promise<string> {
  const point = fromBase64Url(keys.publicKey)
  if (point.length !== 65 || point[0] !== 4) throw new Error('invalid VAPID public key')
  // Importar com x e y faz a plataforma recusar um par que não combina.
  const privateKey = await crypto.subtle.importKey('jwk', {
    kty: 'EC', crv: 'P-256',
    x: toBase64Url(point.slice(1, 33)), y: toBase64Url(point.slice(33)),
    d: toBase64Url(fromBase64Url(keys.privateKey)),
  }, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign'])
  const json = (value: unknown) => toBase64Url(utf8(JSON.stringify(value)))
  const token = `${json({ typ: 'JWT', alg: 'ES256' })}.${json({
    aud: new URL(endpoint).origin,
    exp: Math.floor(now / 1000) + 12 * 3600,
    sub: keys.subject,
  })}`
  const signature = new Uint8Array(await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' }, privateKey, utf8(token)))
  return `vapid t=${token}.${toBase64Url(signature)}, k=${toBase64Url(point)}`
}

/** Confere se a chave privada assina algo que a pública reconhece. */
export async function vapidKeysMatch(keys: VapidKeys): Promise<boolean> {
  try {
    const header = await vapidAuthorization('https://example.com', keys)
    const [head, body, signature] = header.slice('vapid t='.length).split(',')[0].split('.')
    const key = await crypto.subtle.importKey('raw', fromBase64Url(keys.publicKey),
      { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify'])
    return await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key,
      fromBase64Url(signature), utf8(`${head}.${body}`))
  } catch (_) {
    return false
  }
}

export async function sendPush(target: PushTarget, payload: string, keys: VapidKeys): Promise<number> {
  const res = await fetch(target.endpoint, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/octet-stream',
      'Content-Encoding': 'aes128gcm',
      'Authorization': await vapidAuthorization(target.endpoint, keys),
      'TTL': '86400',
    },
    body: await encryptPayload(payload, target.p256dh, target.auth),
  })
  await res.body?.cancel()
  return res.status
}
