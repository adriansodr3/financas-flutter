import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import { groupByDueDate, upcomingDueAlert, type DueAlert } from './due_schedule.ts'
import { sendPush, vapidKeysMatch, type VapidKeys } from './web_push.ts'

const supabaseUrl  = Deno.env.get('SUPABASE_URL')!
const supabaseKey  = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
const vapid: VapidKeys = {
  publicKey: Deno.env.get('VAPID_PUBLIC_KEY') ?? '',
  privateKey: Deno.env.get('VAPID_PRIVATE_KEY') ?? '',
  subject: Deno.env.get('VAPID_EMAIL') || 'mailto:admin@financas.app',
}
if (!/^(mailto:|https:)/.test(vapid.subject)) vapid.subject = `mailto:${vapid.subject}`

// ── Main handler ──────────────────────────────────────────────────────────────

Deno.serve(async (req) => {
  if (req.method !== 'POST') {
    return Response.json({ ok: false, error: 'method_not_allowed' }, { status: 405 })
  }
  const supabase = createClient(supabaseUrl, supabaseKey)

  // O segredo é gerado e guardado no Vault; o agendamento o envia no cabeçalho
  // e o banco confere. Nada para copiar em painel ou no repositório.
  const secret = req.headers.get('x-cron-secret')
  if (!secret) return Response.json({ ok: false, error: 'unauthorized' }, { status: 401 })
  const { data: authorized, error: authErr } = await supabase
    .rpc('finops_check_cron_secret', { p_secret: secret })
  if (authErr) {
    console.error('Could not verify cron secret', authErr.code)
    return Response.json({ ok: false, error: 'authorization_unavailable' }, { status: 500 })
  }
  if (authorized !== true) return Response.json({ ok: false, error: 'unauthorized' }, { status: 401 })

  if (!await vapidKeysMatch(vapid)) {
    console.error('VAPID keys missing or mismatched')
    return Response.json({ ok: false, error: 'vapid_keys_invalid' }, { status: 500 })
  }
  // Só diagnóstico: a chave pública já vai no app; nada é enviado.
  if (new URL(req.url).searchParams.has('check')) {
    return Response.json({ ok: true, check: true, vapidPublicKey: vapid.publicKey })
  }

  // Teste manual: ?test=<id da inscrição> envia um aviso só para aquele aparelho.
  const testId = new URL(req.url).searchParams.get('test')
  if (testId) {
    const { data: target } = await supabase
      .from('push_subscriptions').select('endpoint, p256dh, auth').eq('id', testId).maybeSingle()
    if (!target) return Response.json({ ok: false, error: 'subscription_not_found' }, { status: 404 })
    const status = await sendPush(target, JSON.stringify({
      title: 'Lembrete financeiro',
      body: 'Teste: os avisos de vencimento estão funcionando.',
      tag: 'due-test',
    }), vapid)
    return Response.json({ ok: status >= 200 && status < 300, test: true, pushStatus: status })
  }

  // Avisos de amigos (pedido, mensagem, item compartilhado), montados pelo banco.
  if (new URL(req.url).searchParams.has('notify')) {
    const note = await req.json().catch(() => null)
    if (typeof note?.user_id !== 'string' || typeof note?.title !== 'string') {
      return Response.json({ ok: false, error: 'invalid_notification' }, { status: 400 })
    }
    const { data: targets, error } = await supabase
      .from('push_subscriptions').select('endpoint, p256dh, auth').eq('user_id', note.user_id)
    if (error) return Response.json({ ok: false, error: 'subscriptions_unavailable' }, { status: 500 })
    const payload = JSON.stringify({ title: note.title, body: note.body, tag: note.tag, open: note.open })
    const results = await Promise.all((targets ?? []).map(async (target) => {
      const status = await sendPush(target, payload, vapid).catch(() => 0)
      if (status === 404 || status === 410) {
        await supabase.from('push_subscriptions').delete().eq('endpoint', target.endpoint)
      } else if (status < 200 || status >= 300) {
        console.error('Push rejected', status, new URL(target.endpoint).host)
      }
      return status
    }))
    return Response.json({ ok: true, sent: results.filter((s) => s >= 200 && s < 300).length })
  }

  const today = new Date()

  const { data: expenses, error: expErr } = await supabase
    .from('fixed_expenses')
    .select('id, user_id, due_day, valid_from')
    .eq('active', true)
    .not('due_day', 'is', null)
    .eq('type', 'expense')

  if (expErr) {
    console.error('Could not load due dates', expErr.code)
    return Response.json({ ok: false, error: 'due_dates_unavailable' }, { status: 500 })
  }

  const byUser: Record<string, DueAlert[]> = {}
  for (const exp of expenses ?? []) {
    const alert = upcomingDueAlert(exp, today)
    if (alert) (byUser[exp.user_id] ??= []).push(alert)
  }

  const userIds = Object.keys(byUser)
  if (!userIds.length) return Response.json({ ok: true, sent: 0 })

  // Busca subscriptions dos usuários com alertas
  const { data: subs, error: subErr } = await supabase
    .from('push_subscriptions')
    .select('user_id, endpoint, p256dh, auth')
    .in('user_id', userIds)

  if (subErr) {
    console.error('Could not load push subscriptions', subErr.code)
    return Response.json({ ok: false, error: 'subscriptions_unavailable' }, { status: 500 })
  }
  if (!subs?.length) return Response.json({ ok: true, sent: 0 })

  let sent = 0
  let failed = 0
  const expired = new Set<string>()

  for (const sub of subs) {
    for (const alert of groupByDueDate(byUser[sub.user_id] ?? [])) {
      const daysText =
        alert.daysUntil === 0 ? 'hoje' :
        alert.daysUntil === 1 ? 'amanhã' :
        `em ${alert.daysUntil} dias`
      const bills = alert.count === 1 ? 'Uma conta fixa vence' : `${alert.count} contas fixas vencem`

      // A notification can appear on a locked or shared screen. No financial data.
      const payload = JSON.stringify({
        title: 'Lembrete financeiro',
        body: `${bills} ${daysText}. Abra o app para ver os detalhes.`,
        tag: alert.tag,
      })

      try {
        const status = await sendPush(sub, payload, vapid)
        if (status === 410 || status === 404) {
          expired.add(sub.endpoint)
          break
        }
        if (status >= 200 && status < 300) sent++
        else {
          failed++
          console.error('Push rejected', status, new URL(sub.endpoint).host)
        }
      } catch (error) {
        failed++
        console.error('Push failed', (error as Error).name)
      }
    }
  }

  if (expired.size) {
    const { error } = await supabase
      .from('push_subscriptions').delete().in('endpoint', [...expired])
    if (error) console.error('Could not remove expired subscriptions', error.code)
  }

  return Response.json({ ok: true, sent, failed, expired: expired.size })
})
