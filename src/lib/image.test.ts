import assert from 'node:assert/strict'
import { test } from 'node:test'
import { fitWithin } from './image.ts'

test('a large photo is scaled so its longer edge is 1600', () => {
  assert.deepEqual(fitWithin(4032, 3024), { width: 1600, height: 1200 })
  assert.deepEqual(fitWithin(3024, 4032), { width: 1200, height: 1600 })
})

test('a small photo is left at its size, and nonsense gives nothing to draw', () => {
  assert.deepEqual(fitWithin(800, 600), { width: 800, height: 600 })
  assert.deepEqual(fitWithin(0, 600), { width: 0, height: 0 })
  assert.deepEqual(fitWithin(1600, 1600), { width: 1600, height: 1600 })
})
