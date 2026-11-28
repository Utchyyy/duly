import assert from 'node:assert/strict'
import { test } from 'node:test'
import { auditItems, auditProblem, scoreText } from './audit.ts'

test('score words', () => {
  assert.equal(scoreText(87.5), '88%')
  assert.equal(scoreText(100), '100%')
  assert.equal(scoreText(null), '–')
})

test('only marked areas are sent, with trimmed notes', () => {
  const marks = { a: { result: 'pass' as const, note: '' }, b: { result: null, note: 'x' }, c: { result: 'fail' as const, note: '  streaks ' } }
  assert.deepEqual(auditItems(marks), [
    { item_id: 'a', result: 'pass', note: '' },
    { item_id: 'c', result: 'fail', note: 'streaks' },
  ])
  assert.equal(auditProblem(marks), null)
  assert.equal(auditProblem({ b: { result: null, note: '' } }), 'Mark at least one area.')
  assert.equal(auditProblem({}), 'Mark at least one area.')
})
