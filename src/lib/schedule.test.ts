import assert from 'node:assert/strict'
import { test } from 'node:test'
import { firstCleanDefault, scheduleSummary, windowMinutes } from './schedule.ts'

test('a window within the day', () => {
  assert.equal(windowMinutes('09:00', '11:30'), 150)
  assert.equal(windowMinutes('09:00:00', '17:00:00'), 480)
})

test('a window past midnight counts the night', () => {
  assert.equal(windowMinutes('22:00', '06:00'), 480)
})

test('no window without both times or with equal times', () => {
  assert.equal(windowMinutes('09:00', null), null)
  assert.equal(windowMinutes('', '10:00'), null)
  assert.equal(windowMinutes('09:00', '09:00'), null)
})

test('the first clean starts at the brief\'s time on the next visit day', () => {
  const wed = new Date(2026, 11, 9, 15, 0) // Wed 9 Dec 2026
  assert.equal(firstCleanDefault(['mon', 'thu'], '06:00:00', wed), '2026-12-10T06:00') // tomorrow is a Thursday
  assert.equal(firstCleanDefault(['mon'], '06:00', wed), '2026-12-14T06:00') // the next Monday
  assert.equal(firstCleanDefault(['tue'], '6:30', wed), '2026-12-15T06:30')
})

test('with no days or no start time it is tomorrow, at 09:00 unless the brief says otherwise', () => {
  const wed = new Date(2026, 11, 9, 15, 0)
  assert.equal(firstCleanDefault(null, null, wed), '2026-12-10T09:00')
  assert.equal(firstCleanDefault([], '', wed), '2026-12-10T09:00')
  assert.equal(firstCleanDefault(null, '18:00', wed), '2026-12-10T18:00')
})

test('a timed schedule folds into plain summary lines, with the standards and no minutes', () => {
  const schedule = [{ name: 'Clinical', areas: [{ id: 'a1', name: 'Surgery', minutes: 60, standards: [{ id: 's1', text: 'Floors clean' }, { id: 's2', text: ' Surfaces wiped ' }] }, { id: 'a2', name: 'Reception', minutes: 30, standards: [] }] }]
  assert.equal(scheduleSummary(schedule), 'Clinical: Surgery (Floors clean; Surfaces wiped)\nClinical: Reception')
  assert.equal(scheduleSummary([]), '')
})
