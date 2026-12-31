import assert from 'node:assert/strict'
import { test } from 'node:test'
import { deflateSync, inflateSync } from 'node:zlib'
import { cleanName, InvalidFile, MAX_BYTES, validateFile } from './validate_file.ts'

const inflate = (d: Uint8Array, limit: number) =>
  new Uint8Array(inflateSync(d, { maxOutputLength: limit, finishFlush: 2 }))
const bin = (...parts: (string | number[] | Uint8Array)[]) => new Uint8Array(Buffer.concat(
  parts.map((p) => typeof p === 'string' ? Buffer.from(p, 'latin1') : Buffer.from(p))))
const check = (b: Uint8Array, name: string) => validateFile(b, name, inflate)
const refuses = (b: Uint8Array, name: string, message: RegExp) =>
  assert.throws(() => check(b, name), (e) => e instanceof InvalidFile && message.test(e.message))
const has = (b: Uint8Array, text: string) => Buffer.from(b).includes(Buffer.from(text, 'latin1'))

const seg = (marker: number, body: Uint8Array) =>
  bin([0xff, marker, (body.length + 2) >> 8, (body.length + 2) & 255], body)
const exif = (rotation: number) => seg(0xe1, bin('Exif\0\0MM\0*', [0, 0, 0, 8, 0, 1, 1, 0x12, 0, 3, 0, 0, 0, 1, 0, rotation, 0, 0, 0, 0, 0, 0], 'GPS-SECRETO'))
const jpeg = (extra: Uint8Array = bin(), tail = '', w = 10) => bin([0xff, 0xd8], extra,
  seg(0xc0, bin([8, 0, 10, w >> 8, w & 255, 1, 1, 0x11, 0])), seg(0xda, bin([1, 1, 0, 0, 63, 0])),
  [1, 2, 0xff, 0, 3, 0xff, 0xd0, 4, 0xff, 0xd9], tail)
const chunk = (type: string, body: Uint8Array) =>
  bin([body.length >>> 24, (body.length >> 16) & 255, (body.length >> 8) & 255, body.length & 255], type, body, [0, 0, 0, 0])
const png = (extra = bin(), tail = '', w = 10) => bin('\x89PNG\r\n\x1a\n',
  chunk('IHDR', bin([0, 0, w >> 8, w & 255, 0, 0, 0xff, 10, 8, 2, 0, 0, 0])), extra,
  chunk('IDAT', bin([1, 2])), chunk('IEND', bin()), tail)
const pdf = (body: string | Uint8Array) => bin('%PDF-1.7\n', body, '\ntrailer<</Root 1 0 R>>\n%%EOF\n')
const objStm = (content: string, filter = '/Filter/FlateDecode') => bin(
  `5 0 obj<</Type/ObjStm/N 1${filter}>>stream\n`,
  filter ? deflateSync(Buffer.from(content)) : content, '\nendstream endobj')

test('aceita arquivos verdadeiros', () => {
  assert.equal(check(jpeg(), 'foto.JPEG').extension, 'jpg')
  assert.equal(check(png(), 'print.png').mime, 'image/png')
  const file = pdf('1 0 obj<</Type/Catalog/OpenAction[2 0 R/Fit]>>endobj')
  assert.deepEqual(check(file, 'pix.pdf').bytes, file)
  check(pdf(objStm('<</Type/Page>>')), 'a.pdf')
})

test('recusa extensão proibida, ausente ou dupla', () => {
  for (const name of ['v.exe', 'nota.pdf.exe', 'a.svg', 'a.html', 'semextensao', '.pdf', 'a.pdf.', 'a.constructor', 'a.pdf\u202Eexe']) {
    refuses(pdf(''), name, /Formato não aceito/)
  }
})

test('recusa conteúdo diferente da extensão', () => {
  refuses(bin('MZ\x90\0programa'), 'nota.pdf', /não corresponde/)
  refuses(bin('<html><script>1</script>'), 'nota.png', /não corresponde/)
  refuses(bin('PK\x03\x04'), 'nota.jpg', /não corresponde/)
  refuses(png(), 'foto.jpg', /não corresponde/)
  refuses(bin('lixo%PDF-1.7 %%EOF'), 'a.pdf', /não corresponde/)
})

test('remove localização, comentários e dados colados na imagem', () => {
  const out = check(jpeg(bin(exif(6), seg(0xfe, bin('<script>')), seg(0xe5, bin('oculto'))), 'PK\x03\x04virus'), 'a.jpg').bytes
  for (const text of ['GPS-SECRETO', '<script>', 'oculto', 'virus']) assert.equal(has(out, text), false, text)
  assert.equal(has(out, 'Exif\0\0MM\0*'), true) // só a rotação
  assert.equal(out[2 + 4 + 6 + 8 + 2 + 9], 6)
  assert.deepEqual(check(out, 'a.jpg').bytes, out)
  const clean = check(png(chunk('tEXt', bin('<script>')), 'PK\x03\x04virus'), 'a.png').bytes
  assert.equal(has(clean, 'script') || has(clean, 'virus'), false)
})

test('recusa imagem cortada, gigante ou malformada', () => {
  refuses(jpeg().slice(0, -2), 'a.jpg', /incompleto/)
  refuses(bin([0xff, 0xd8, 0xff, 0xd9]), 'a.jpg', /incompleto/)
  refuses(bin([0xff, 0xd8, 0xff]), 'a.jpg', /incompleto/)
  refuses(bin([0xff, 0xd8, 0xff, 0xe0, 0xff, 0xff]), 'a.jpg', /incompleto/)
  refuses(png().slice(0, -5), 'a.png', /incompleto/)
  refuses(png(bin(), '', 60000), 'a.png', /dimensões/)
})

test('recusa PDF com conteúdo ativo, disfarçado ou comprimido', () => {
  for (const body of ['<</S/JavaScript/JS(app.alert(1))>>', '<</S /Launch /F(cmd.exe)>>', '<</Names<</EmbeddedFiles 3 0 R>>>>',
    '<</S/J#61vaScript>>', '<</AcroForm<</XFA 4 0 R>>>>', '<</Type/EmbeddedFile>>']) {
    refuses(pdf(body), 'a.pdf', /recusado/)
    refuses(pdf(objStm(body)), 'a.pdf', /recusado/)
    refuses(pdf(objStm(body, '')), 'a.pdf', /recusado/)
  }
  refuses(pdf(objStm('x', '/Filter[/ASCII85Decode/FlateDecode]')), 'a.pdf', /recusado/)
  refuses(pdf(objStm('x', '/Filter 9 0 R')), 'a.pdf', /recusado/)
  refuses(pdf('<</Encrypt 9 0 R>>'), 'a.pdf', /senha/)
  refuses(bin(pdf(''), 'PK'.repeat(2000)), 'a.pdf', /incompleto/)
})

test('aceita as listas vazias que o FPDF escreve em todo PDF', () => {
  check(pdf('31 0 obj\n<<\n/Type /Catalog\n/Pages 1 0 R\n/Names <<\n/EmbeddedFiles << /Names [\n  \n] >>\n>>\n>>\nendobj'), 'pix.pdf')
  check(pdf(objStm('<</Names<</JavaScript<</Names[]>>/EmbeddedFiles<</Names[]>>>>>>')), 'pix.pdf')
})

test('lista vazia não serve de disfarce para anexo ou script', () => {
  const empty = '/EmbeddedFiles<</Names[]>>'
  for (const body of ['/EmbeddedFiles<</Names[(a)5 0 R]>>', '/EmbeddedFiles<</Names[]/Kids[5 0 R]>>',
    `${empty}/EmbeddedFiles 5 0 R`, `${empty}<</S/JavaScript/JS(x)>>`, `${empty}<</Type/Filespec/EF<</F 9 0 R>>>>`,
    '<</Type/Filespec/EF 9 0 R>>', '<</Subtype/FileAttachment/FS 9 0 R>>', '/EmbeddedFiles<</Names[%\n(a)5 0 R]>>']) {
    refuses(pdf(body), 'a.pdf', /recusado/)
    refuses(pdf(objStm(body)), 'a.pdf', /recusado/)
  }
})

test('recusa bomba de compressão, vazio e grande demais', () => {
  refuses(pdf(objStm('0'.repeat(30 * 1024 * 1024))), 'a.pdf', /incompleto/)
  refuses(bin(), 'a.pdf', /vazio/)
  refuses(new Uint8Array(MAX_BYTES + 1), 'a.pdf', /5 MB/)
})

test('PDF forjado para ocupar o servidor é recusado rápido', () => {
  const start = performance.now()
  refuses(pdf('/ObjStm ' + 'stream\n'.repeat(700_000)), 'a.pdf', /complexo|incompleto/)
  refuses(pdf('/ObjStm ' + '<</Type/ObjStm>>stream\n'.repeat(200_000)), 'a.pdf', /complexo|incompleto/)
  assert.ok(performance.now() - start < 1500)
})

test('limpa o nome exibido', () => {
  assert.equal(cleanName('../../etc/nota  fiscal<b>.PDF').name, 'nota fiscalb.pdf')
  assert.equal(cleanName('C:\\temp\\pix.png').name, 'pix.png')
  assert.equal(cleanName('a'.repeat(300) + '.pdf').name.length, 84)
  assert.equal(cleanName('João\u202E\u0000 café.jpg').name, 'João café.jpg')
})

test('lixo aleatório nunca trava nem passa por imagem', () => {
  let seed = 7
  const rnd = () => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) / 0x7fffffff
  for (let i = 0; i < 3000; i++) {
    const base = (i % 2 ? jpeg(exif(6)) : png()).slice()
    for (let k = 0; k < 4; k++) base[3 + Math.floor(rnd() * (base.length - 3))] = Math.floor(rnd() * 256)
    try {
      check(base, i % 2 ? 'a.jpg' : 'a.png')
    } catch (e) {
      assert.ok(e instanceof InvalidFile, String(e))
    }
  }
})
