import { Inflate } from 'npm:fflate@0.8.2'

/** Descompacta zlib parando no limite, para não expandir uma "bomba". */
export function inflate(data: Uint8Array, limit: number): Uint8Array {
  const parts: Uint8Array[] = []
  let total = 0
  const stream = new Inflate((chunk: Uint8Array) => {
    total += chunk.length
    if (total > limit) throw new Error('inflate limit')
    parts.push(chunk)
  })
  const body = data.subarray(2) // cabeçalho zlib
  for (let at = 0; at < body.length; at += 16384) {
    stream.push(body.subarray(at, at + 16384), at + 16384 >= body.length)
  }
  const out = new Uint8Array(total)
  let at = 0
  for (const part of parts) {
    out.set(part, at)
    at += part.length
  }
  return out
}
