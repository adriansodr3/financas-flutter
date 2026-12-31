const ALERT_DAYS = new Set([0, 1, 3, 7])
const SAO_PAULO_DATE = new Intl.DateTimeFormat('en-US', {
  timeZone: 'America/Sao_Paulo',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
})
const DAY_MS = 86_400_000

type FixedExpenseForAlert = {
  id: string
  due_day: number
  valid_from: string
}

export type DueAlert = {
  daysUntil: number
  iso: string
  tag: string
}

/** Compare calendar days, not device/server instants or day-of-month subtraction. */
export function upcomingDueAlert(expense: FixedExpenseForAlert, now: Date): DueAlert | null {
  if (!Number.isInteger(expense.due_day) || expense.due_day < 1 || expense.due_day > 31
      || !/^\d{4}-\d{2}-\d{2}$/.test(expense.valid_from)) {
    return null
  }

  const pieces = SAO_PAULO_DATE.formatToParts(now)
  const year = Number(pieces.find((part) => part.type === 'year')?.value)
  const monthIndex = Number(pieces.find((part) => part.type === 'month')?.value) - 1
  const day = Number(pieces.find((part) => part.type === 'day')?.value)
  const today = Date.UTC(year, monthIndex, day)

  // At most the current or next month is inside a seven-day window.
  for (const offset of [0, 1]) {
    const dueMonth = monthIndex + offset
    const lastDay = new Date(Date.UTC(year, dueMonth + 1, 0)).getUTCDate()
    const due = Date.UTC(year, dueMonth, Math.min(expense.due_day, lastDay))
    const daysUntil = Math.round((due - today) / DAY_MS)
    if (!ALERT_DAYS.has(daysUntil)) continue

    const iso = new Date(due).toISOString().slice(0, 10)
    if (iso < expense.valid_from) continue
    return { daysUntil, iso, tag: `due-${expense.id}-${iso}` }
  }

  return null
}

/** Um aviso por dia de vencimento, com a quantidade de contas. */
export function groupByDueDate(alerts: DueAlert[]): (DueAlert & { count: number })[] {
  const groups = new Map<string, DueAlert & { count: number }>()
  for (const alert of alerts) {
    const group = groups.get(alert.iso)
    if (group) group.count++
    else groups.set(alert.iso, { ...alert, tag: `due-${alert.iso}`, count: 1 })
  }
  return [...groups.values()].sort((a, b) => a.daysUntil - b.daysUntil)
}
