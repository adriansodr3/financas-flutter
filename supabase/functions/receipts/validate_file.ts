// Valida comprovantes pelo conteúdo, não pelo nome nem pelo tipo informado.
// Imagens são reescritas só com as partes necessárias para exibir (sem GPS,
// sem dados colados no fim). PDF com conteúdo ativo é recusado.
// Não é um antivírus: reduz o que um arquivo consegue carregar.

type Bytes = Uint8Array<ArrayBuffer>
export type Inflater = (data: Uint8Array, limit: number) => Uint8Array
export type ValidFile = { bytes: Bytes; mime: string; extension: string; name: string }

export const MAX_BYTES = 5 * 1024 * 1024
const MAX_PIXELS = 50_000_000
const MAX_INFLATED = 20 * 1024 * 1024
const MAX_STREAMS = 20_000
const EXTENSIONS: Record<string, string> = {
  jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', pdf: 'application/pdf',
}
const CANONICAL: Record<string, string> = {
  'image/jpeg': 'jpg', 'image/png': 'png', 'application/pdf': 'pdf',
}

/** Mensagem segura para mostrar a quem enviou. */
export class InvalidFile extends Error {}
const damaged = () => new InvalidFile('O arquivo está incompleto ou danificado.')

const ascii = (b: Uint8Array, at: number, text: string) =>
  at + text.length <= b.length && [...text].every((c, i) => b[at + i] === c.charCodeAt(0))
const u16 = (b: Uint8Array, at: number) => (b[at] << 8) | b[at + 1]
const u32 = (b: Uint8Array, at: number) => u16(b, at) * 65536 + u16(b, at + 2)

function join(parts: Uint8Array[]): Bytes {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0))
  let at = 0
  for (const part of parts) {
    out.set(part, at)
    at += part.length
  }
  return out as Bytes
}

function checkSize(width: number, height: number) {
  if (!width || !height) throw damaged()
  if (width * height > MAX_PIXELS) throw new InvalidFile('A imagem tem dimensões grandes demais.')
}

/** Nome só para exibição: sem caminho, controle ou inversão de texto. */
export function cleanName(raw: string): { name: string; extension: string } {
  const base = raw.normalize('NFC').split(/[/\\]/).pop()!
    .replace(/[\p{Cc}\p{Cf}\p{Co}\p{Cs}<>:"|?*]/gu, '').replace(/\s+/g, ' ').trim()
  const dot = base.lastIndexOf('.')
  const extension = dot > 0 ? base.slice(dot + 1).toLowerCase() : ''
  if (!Object.hasOwn(EXTENSIONS, extension)) {
    throw new InvalidFile('Formato não aceito. Envie JPG, PNG ou PDF.')
  }
  const stem = [...base.slice(0, dot).trim()].slice(0, 80).join('') || 'comprovante'
  return { name: `${stem}.${extension}`, extension }
}

// ── JPEG ─────────────────────────────────────────────────────

/** Única informação do EXIF preservada: a rotação da foto. */
function exifOrientation(b: Uint8Array): number {
  if (!ascii(b, 0, 'Exif\0\0') || b.length < 14) return 1
  const t = b.subarray(6)
  const little = ascii(t, 0, 'II')
  if (!little && !ascii(t, 0, 'MM')) return 1
  const r16 = (at: number) => little ? t[at] | (t[at + 1] << 8) : u16(t, at)
  const r32 = (at: number) => little ? r16(at) + r16(at + 2) * 65536 : u32(t, at)
  const ifd = r32(4)
  if (ifd + 2 > t.length) return 1
  const count = r16(ifd)
  for (let i = 0; i < count; i++) {
    const at = ifd + 2 + i * 12
    if (at + 12 > t.length) break
    if (r16(at) === 0x0112) {
      const value = r16(at + 8)
      return value >= 1 && value <= 8 ? value : 1
    }
  }
  return 1
}

const orientationSegment = (value: number) => new Uint8Array([
  0xff, 0xe1, 0, 34, 0x45, 0x78, 0x69, 0x66, 0, 0, 0x4d, 0x4d, 0, 42, 0, 0, 0, 8,
  0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, value, 0, 0, 0, 0, 0, 0,
])

function sanitizeJpeg(b: Uint8Array): Bytes {
  const out: Uint8Array[] = [b.subarray(0, 2)]
  let at = 2, frame = false, scan = false
  for (;;) {
    if (b[at] !== 0xff) throw damaged()
    while (b[at + 1] === 0xff) at++
    const marker = b[at + 1]
    if (marker === undefined || marker === 0x00 || marker === 0xd8) throw damaged()
    if (marker === 0xd9) {
      if (!frame || !scan) throw damaged()
      out.push(b.subarray(at, at + 2))
      return join(out) // Tudo depois do fim da imagem é descartado.
    }
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      at += 2
      continue
    }
    const length = u16(b, at + 2)
    const end = at + 2 + length
    if (!(length >= 2) || end > b.length) throw damaged()
    const segment = b.subarray(at, end), body = b.subarray(at + 4, end)
    if (marker >= 0xe0 && marker <= 0xef) {
      if (marker === 0xe1) {
        const rotation = exifOrientation(body)
        if (rotation !== 1) out.push(orientationSegment(rotation))
      } else if ((marker === 0xe0 && ascii(body, 0, 'JFIF\0')) ||
          (marker === 0xe2 && ascii(body, 0, 'ICC_PROFILE\0')) ||
          (marker === 0xee && ascii(body, 0, 'Adobe'))) {
        out.push(segment)
      }
    } else if (marker !== 0xfe) {
      const isFrame = marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)
      if (isFrame) {
        if (body.length < 6) throw damaged()
        checkSize(u16(body, 3), u16(body, 1))
        frame = true
      }
      out.push(segment)
    }
    at = end
    if (marker === 0xda) {
      scan = true
      const start = at
      while (at < b.length &&
          !(b[at] === 0xff && b[at + 1] !== 0 && !(b[at + 1] >= 0xd0 && b[at + 1] <= 0xd7))) at++
      if (at + 1 >= b.length) throw damaged()
      out.push(b.subarray(start, at))
    }
  }
}

// ── PNG ──────────────────────────────────────────────────────

const PNG_KEEP = new Set(['IHDR', 'PLTE', 'IDAT', 'IEND', 'tRNS', 'gAMA', 'cHRM', 'sRGB', 'iCCP', 'pHYs'])

function sanitizePng(b: Uint8Array): Bytes {
  const out: Uint8Array[] = [b.subarray(0, 8)]
  let at = 8, first = true, data = false
  for (;;) {
    if (at + 12 > b.length) throw damaged()
    const end = at + 12 + u32(b, at)
    if (end > b.length) throw damaged()
    const type = String.fromCharCode(...b.subarray(at + 4, at + 8))
    if (first !== (type === 'IHDR')) throw damaged()
    if (first) {
      if (end - at !== 25) throw damaged()
      checkSize(u32(b, at + 8), u32(b, at + 12))
    }
    first = false
    if (type === 'IDAT') data = true
    if (PNG_KEEP.has(type)) out.push(b.subarray(at, end))
    if (type === 'IEND') {
      if (!data) throw damaged()
      return join(out)
    }
    at = end
  }
}

// ── PDF ──────────────────────────────────────────────────────

// Um nome pode vir disfarçado, como /J#61vaScript.
const plainNames = (text: string) =>
  text.replace(/#([0-9a-fA-F]{2})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)))
const ACTIVE = /\/(?:JavaScript|Launch|EmbeddedFiles?|FileAttachment|RichMedia|XFA|SubmitForm|ImportData)(?![A-Za-z0-9])|\/EF\s*(?:<<|\d+\s+\d+\s+R)/
// Geradores comuns em bancos (FPDF) sempre escrevem estas listas, mesmo vazias.
// Só a forma exatamente vazia é tolerada; qualquer item a mais volta a recusar.
const EMPTY_LIST = /\/(?:EmbeddedFiles|JavaScript)\s*<<\s*\/Names\s*\[\s*\]\s*>>/g
const hasActiveContent = (text: string) => ACTIVE.test(text.replace(EMPTY_LIST, ' '))

function checkPdf(b: Uint8Array, inflate: Inflater) {
  const raw = new TextDecoder('latin1').decode(b)
  if (!raw.slice(-1024).includes('%%EOF')) throw damaged()
  const text = plainNames(raw)
  if (/\/Encrypt(?![A-Za-z0-9])/.test(text)) {
    throw new InvalidFile('PDF com senha não é aceito. Envie uma versão sem senha ou um print.')
  }
  const refuse = () => new InvalidFile('Este PDF tem scripts, formulários ou anexos embutidos e foi recusado. Envie um print.')
  if (hasActiveContent(text)) throw refuse()

  // Objetos podem estar comprimidos; abre esses blocos e procura de novo.
  if (!/\/ObjStm(?![A-Za-z0-9])/.test(text)) return
  let budget = MAX_INFLATED, count = 0
  const streams = /(?<!end)stream\r?\n/g
  for (let match; (match = streams.exec(raw));) {
    if (++count > MAX_STREAMS) throw new InvalidFile('O PDF é complexo demais. Envie um print.')
    // Janela fixa: sem ela, um PDF forjado faria a busca crescer sem limite.
    const before = raw.slice(Math.max(match.index - 4096, 0), match.index)
    const dict = plainNames(before.slice(before.lastIndexOf('obj') + 1))
    if (!/\/ObjStm(?![A-Za-z0-9])/.test(dict)) continue
    const filter = /\/Filter\s*(\[[^\]]*\]|\/[A-Za-z0-9]+)?/.exec(dict)
    const start = match.index + match[0].length
    const end = raw.indexOf('endstream', start)
    if (end < 0) throw damaged()
    let content = b.subarray(start, end)
    if (filter) {
      if (!/^\[?\s*\/(?:FlateDecode|Fl)\s*\]?$/.test(filter[1] ?? '') || /\/Predictor/.test(dict)) throw refuse()
      try {
        content = inflate(content, budget) as Bytes
      } catch (_) {
        throw damaged()
      }
      budget -= content.length
    }
    if (hasActiveContent(plainNames(new TextDecoder('latin1').decode(content)))) throw refuse()
  }
}

// ── Entrada ──────────────────────────────────────────────────

export function validateFile(input: Uint8Array, rawName: string, inflate: Inflater): ValidFile {
  const { name, extension } = cleanName(rawName)
  if (!input.length) throw new InvalidFile('O arquivo está vazio.')
  if (input.length > MAX_BYTES) throw new InvalidFile('O arquivo passa do limite de 5 MB.')

  let mime = '', bytes = input as Bytes
  if (input[0] === 0xff && input[1] === 0xd8 && input[2] === 0xff) mime = 'image/jpeg'
  else if (ascii(input, 0, '\x89PNG\r\n\x1a\n')) mime = 'image/png'
  else if (ascii(input, 0, '%PDF-')) mime = 'application/pdf'

  if (mime !== EXTENSIONS[extension]) {
    throw new InvalidFile('O conteúdo do arquivo não corresponde à extensão. Envie um JPG, PNG ou PDF verdadeiro.')
  }
  if (mime === 'image/jpeg') bytes = sanitizeJpeg(input)
  else if (mime === 'image/png') bytes = sanitizePng(input)
  else checkPdf(input, inflate)
  return { bytes, mime, extension: CANONICAL[mime], name }
}
