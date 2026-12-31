import assert from 'node:assert/strict'
import { test } from 'node:test'
import { groupByDueDate, upcomingDueAlert } from './due_schedule.ts'

const expense = { id: 'bill-one', due_day: 2, valid_from: '2026-12-01' }

test('checks dates across the month and year boundary', () => {
  const now = new Date('2026-12-26T12:00:00Z')
  assert.deepEqual(upcomingDueAlert(expense, now), {
    daysUntil: 7, iso: '2027-01-02', tag: 'due-bill-one-2027-01-02',
  })
})

test('uses date in São Paulo instead of UTC', () => {
  const now = new Date('2027-01-02T01:00:00Z')
  assert.equal(upcomingDueAlert(expense, now)?.daysUntil, 1)
})

test('clamps day 31 to the last day in short months', () => {
  const now = new Date('2027-02-27T12:00:00Z')
  const alert = upcomingDueAlert({ ...expense, due_day: 31 }, now)
  assert.equal(alert?.iso, '2027-02-28')
  assert.equal(alert?.daysUntil, 1)
})

test('skips an occurrence before the starts-on date', () => {
  const now = new Date('2026-12-26T12:00:00Z')
  assert.equal(upcomingDueAlert({ ...expense, valid_from: '2027-02-01' }, now), null)
})

test('gives distinct tags to distinct bills on the same date', () => {
  const now = new Date('2027-01-02T12:00:00Z')
  const first = upcomingDueAlert(expense, now)
  const second = upcomingDueAlert({ ...expense, id: 'bill-two' }, now)
  assert.ok(first)
  assert.ok(second)
  assert.notEqual(first.tag, second.tag)
})

test('sends one alert per due date with the number of bills', () => {
  const groups = groupByDueDate([
    { daysUntil: 7, iso: '2027-01-13', tag: 'a' },
    { daysUntil: 1, iso: '2027-01-07', tag: 'b' },
    { daysUntil: 7, iso: '2027-01-13', tag: 'c' },
  ])
  assert.deepEqual(groups.map((g) => [g.iso, g.count, g.tag]), [
    ['2027-01-07', 1, 'due-2027-01-07'], ['2027-01-13', 2, 'due-2027-01-13'],
  ])
})
