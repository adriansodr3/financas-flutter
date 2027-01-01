import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import vm from 'node:vm'

const code = readFileSync(new URL('./voice.js', import.meta.url), 'utf8')
const tick = () => new Promise((r) => setTimeout(r, 5))

function load({ supported = ['audio/mp4'], mic } = {}) {
  const tracks = [{ stopped: false, stop() { this.stopped = true } }], handlers = {}
  class MediaRecorder {
    static isTypeSupported(t) { return supported.includes(t) }
    constructor(_, o) { this.mimeType = o.mimeType || 'audio/webm'; this.state = 'inactive' }
    start() { this.state = 'recording' }
    stop() {
      this.state = 'inactive'
      queueMicrotask(() => { this.ondataavailable({ data: new Blob([new Uint8Array([1, 2, 3])]) }); this.onstop() })
    }
  }
  const document = { hidden: false, addEventListener: (n, f) => { handlers[n] = f } }
  const window = { MediaRecorder }
  vm.runInNewContext(code, { window, MediaRecorder, document, performance, setTimeout, clearTimeout, Blob, Uint8Array, URL, Math,
    Audio: class {}, navigator: { mediaDevices: { getUserMedia: mic ?? (async () => ({ getTracks: () => tracks })) } } })
  return { w: window, tracks, hide() { document.hidden = true; handlers.visibilitychange() } }
}
const start = (w, ended = () => {}) => new Promise((ok) => w.voiceStart(() => ok('ok'), (e) => ok(e), ended))
const stop = (w) => new Promise((ok) => w.voiceStop((b, t, ms) => ok({ n: b.length, t, ms }), (e) => ok({ e })))

test('grava, entrega o áudio e solta o microfone', async () => {
  const { w, tracks } = load()
  assert.equal(await start(w), 'ok')
  const r = await stop(w)
  assert.equal(r.n, 3)
  assert.equal(r.t, 'audio/mp4')
  assert.ok(r.ms >= 0)
  assert.equal(tracks[0].stopped, true)
  assert.equal(await start(w), 'ok') // dá para gravar de novo
  w.voiceCancel()
})

test('cancelar solta o microfone e não entrega nada', async () => {
  const { w, tracks } = load()
  let ended = 0
  await start(w, () => ended++)
  w.voiceCancel()
  await tick()
  assert.equal(tracks[0].stopped, true)
  assert.equal(ended, 0)
  assert.deepEqual(await stop(w), { e: 'none' })
})

test('cancelar enquanto a permissão está na tela', async () => {
  let allow
  const { w, tracks } = load({ mic: () => new Promise((r) => { allow = r }) })
  w.voiceStart(() => assert.fail(), () => assert.fail(), () => {})
  w.voiceCancel()
  allow({ getTracks: () => tracks })
  await tick()
  assert.equal(tracks[0].stopped, true)
})

test('app em segundo plano: guarda o que foi gravado', async () => {
  const { w, hide } = load()
  let ended = 0
  await start(w, () => ended++)
  hide()
  await tick()
  assert.equal(ended, 1)
  assert.equal((await stop(w)).n, 3)
})

test('permissão negada', async () => {
  const { w } = load({ mic: async () => { throw Object.assign(new Error(), { name: 'NotAllowedError' }) } })
  assert.equal(await start(w), 'NotAllowedError')
  assert.equal(await start(w), 'NotAllowedError') // não fica presa
})
