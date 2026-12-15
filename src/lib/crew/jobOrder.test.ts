import assert from 'node:assert/strict'
import { test } from 'node:test'
import { orderCrewJobs } from './jobOrder.ts'

const row = (id: string, start: string, end: string) => ({ id, job: { scheduled_start: start, scheduled_end: end } })
const now = new Date('2026-12-10T12:00:00Z')

test('visits still to come are soonest first, whatever order they were assigned in', () => {
  const rows = [row('c', '2026-12-31T06:00:00Z', '2026-12-31T09:30:00Z'), row('a', '2026-12-14T06:00:00Z', '2026-12-14T09:30:00Z'), row('b', '2026-12-17T06:00:00Z', '2026-12-17T09:30:00Z')]
  assert.deepEqual(orderCrewJobs(rows, now).upcoming.map((r) => r.id), ['a', 'b', 'c'])
})

test('earlier visits come after them, newest first', () => {
  const rows = [row('old', '2026-12-01T06:00:00Z', '2026-12-01T09:30:00Z'), row('recent', '2026-12-09T06:00:00Z', '2026-12-09T09:30:00Z'), row('next', '2026-12-11T06:00:00Z', '2026-12-11T09:30:00Z')]
  const o = orderCrewJobs(rows, now)
  assert.deepEqual(o.upcoming.map((r) => r.id), ['next'])
  assert.deepEqual(o.earlier.map((r) => r.id), ['recent', 'old'])
})

test('a visit under way today still counts as to come, and an assignment with no visit is left out', () => {
  const rows = [row('now', '2026-12-10T06:00:00Z', '2026-12-10T15:00:00Z'), { id: 'gone', job: null }]
  const o = orderCrewJobs(rows, now)
  assert.deepEqual(o.upcoming.map((r) => r.id), ['now'])
  assert.equal(o.earlier.length, 0)
})

test('a cancelled visit is left off the list, whenever it was', () => {
  const rows = [
    { id: 'dup', job: { scheduled_start: '2026-12-14T06:00:00Z', scheduled_end: '2026-12-14T09:30:00Z', status: 'cancelled' } },
    { id: 'keep', job: { scheduled_start: '2026-12-14T06:00:00Z', scheduled_end: '2026-12-14T09:30:00Z', status: 'matched' } },
    { id: 'old', job: { scheduled_start: '2026-12-01T06:00:00Z', scheduled_end: '2026-12-01T09:30:00Z', status: 'cancelled' } },
  ]
  const o = orderCrewJobs(rows, now)
  assert.deepEqual(o.upcoming.map((r) => r.id), ['keep'])
  assert.equal(o.earlier.length, 0)
})
