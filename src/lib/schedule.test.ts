import assert from 'node:assert/strict'
import { test } from 'node:test'
import { windowMinutes } from './schedule.ts'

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
