import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { webcrypto } from 'node:crypto'
import vm from 'node:vm'

const code = readFileSync(new URL('./biometric.js', import.meta.url), 'utf8')
const SALT = btoa('s'.repeat(32))
const secret = new Uint8Array(32).fill(7).buffer

function load(credentials) {
  const window = { PublicKeyCredential: credentials ? { isUserVerifyingPlatformAuthenticatorAvailable: async () => true } : undefined }
  vm.runInNewContext(code, { window, PublicKeyCredential: window.PublicKeyCredential, navigator: { credentials },
    location: { hostname: 'app.test' }, crypto: webcrypto, btoa, atob, Uint8Array, Promise, AbortController })
  return window
}
const cred = (prf) => ({ rawId: new Uint8Array([1, 2, 3]).buffer, getClientExtensionResults: () => ({ prf }) })
const call = (fn, ...args) => new Promise((ok) => fn(...args, (id, s) => ok({ id, s }), (error) => ok({ error })))

test('exige reconhecimento da pessoa no próprio aparelho', async () => {
  let asked
  const w = load({ create: async (o) => { asked = o.publicKey; return cred({ enabled: true, results: { first: secret } }) } })
  const r = await call(w.bioCreate, 'a@b.c', SALT)
  assert.equal(asked.authenticatorSelection.userVerification, 'required')
  assert.equal(asked.authenticatorSelection.authenticatorAttachment, 'platform')
  assert.equal(asked.rp.id, 'app.test')
  assert.equal(r.id, 'AQID')
  assert.equal(atob(r.s).length, 32)
})

test('segredo só no segundo reconhecimento', async () => {
  const w = load({ create: async () => cred({ enabled: true }) })
  assert.deepEqual(await call(w.bioCreate, 'a', SALT), { id: 'AQID', s: '' })
})

test('sem suporte: avisa em vez de fingir proteção', async () => {
  assert.deepEqual(await call(load({ create: async () => cred(undefined) }).bioCreate, 'a', SALT), { error: 'unsupported' })
  assert.deepEqual(await call(load({ get: async () => cred({}) }).bioUnlock, 'AQID', SALT), { error: 'unsupported' })
  assert.deepEqual(await call(load(undefined).bioCreate, 'a', SALT), { error: 'unsupported' })
  assert.equal(await new Promise(load(undefined).bioAvailable), false)
})

test('um pedido novo encerra o anterior', async () => {
  const signals = []
  const w = load({ get: (o) => { signals.push(o.signal); return new Promise(() => {}) } })
  w.bioUnlock('AQID', SALT, () => {}, () => {})
  w.bioUnlock('AQID', SALT, () => {}, () => {})
  assert.equal(signals[0].aborted, true)
  assert.equal(signals[1].aborted, false)
})

test('desbloqueio pede a mesma credencial e repassa o cancelamento', async () => {
  let asked
  const ok = load({ get: async (o) => { asked = o.publicKey; return cred({ results: { first: secret } }) } })
  assert.equal(atob((await call(ok.bioUnlock, 'AQID', SALT)).s).length, 32)
  assert.equal(asked.userVerification, 'required')
  assert.deepEqual([...asked.allowCredentials[0].id], [1, 2, 3])
  const no = load({ get: async () => { throw Object.assign(new Error(), { name: 'NotAllowedError' }) } })
  assert.deepEqual(await call(no.bioUnlock, 'AQID', SALT), { error: 'NotAllowedError' })
})
