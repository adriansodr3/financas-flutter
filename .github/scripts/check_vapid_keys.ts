// Confere o par VAPID sem exibir nenhuma chave.
import { vapidKeysMatch } from '../../supabase/functions/send-due-alerts/web_push.ts'

const publicKey = (process.env.VAPID_PUBLIC_KEY ?? '').trim()
const privateKey = (process.env.VAPID_PRIVATE_KEY ?? '').trim()
console.log(`Chave pública presente: ${publicKey !== ''}; privada presente: ${privateKey !== ''}`)
if (!await vapidKeysMatch({ publicKey, privateKey, subject: 'mailto:check@example.com' })) {
  console.error('As chaves VAPID estão ausentes ou não formam um par. Nada foi gravado.')
  process.exit(1)
}
console.log('O par de chaves combina.')
