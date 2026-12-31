import assert from 'node:assert/strict'
import { test } from 'node:test'
import { encryptPayload, fromBase64Url, toBase64Url, vapidKeysMatch } from './web_push.ts'

const ecdh = { name: 'ECDH', namedCurve: 'P-256' }

// RFC 8291, seção 5 e apêndice A.
test('reproduz a mensagem de exemplo da RFC 8291', async () => {
  const pub = 'BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8'
  const point = fromBase64Url(pub)
  const jwk = { kty: 'EC', crv: 'P-256', x: toBase64Url(point.slice(1, 33)), y: toBase64Url(point.slice(33)) }
  const keys = {
    publicKey: await crypto.subtle.importKey('jwk', jwk, ecdh, true, []),
    privateKey: await crypto.subtle.importKey('jwk',
      { ...jwk, d: 'yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw' }, ecdh, true, ['deriveBits']),
  }
  const body = await encryptPayload(
    'When I grow up, I want to be a watermelon',
    'BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4',
    'BTBZMqHH6r4Tts7J_aSIgg',
    { salt: fromBase64Url('DGv6ra1nlYgDCS1FRnbzlw'), keys })
  assert.equal(toBase64Url(body),
    'DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN')
})

test('reconhece par VAPID válido e recusa par trocado', async () => {
  const pair = async () => {
    const k = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify'])
    return {
      publicKey: toBase64Url(new Uint8Array(await crypto.subtle.exportKey('raw', k.publicKey))),
      privateKey: (await crypto.subtle.exportKey('jwk', k.privateKey)).d!,
      subject: 'mailto:a@example.com',
    }
  }
  const a = await pair(), b = await pair()
  assert.equal(await vapidKeysMatch(a), true)
  assert.equal(await vapidKeysMatch({ ...a, privateKey: b.privateKey }), false)
  assert.equal(await vapidKeysMatch({ ...a, publicKey: '' }), false)
})
