import assert from 'node:assert/strict'
import { test } from 'node:test'
import { checkFocusPhoto, finishProblem, focusPhotoPath, isOverdue, overdueText } from './focus.ts'

test('photo paths have the shape the database wants', () => {
  const p = focusPhotoPath('abc', 'pre', 'My Photo (1).JPG', 1700000000000)
  assert.equal(p, 'abc/pre-1700000000000-my-photo-1.jpg')
  assert.ok(p.startsWith('abc/pre-'))
  assert.equal(p.split('/').length, 2)
  assert.ok(focusPhotoPath('abc', 'post', '../../x.png', 1).startsWith('abc/post-1-'))
  assert.equal(focusPhotoPath('abc', 'post', '../../x.png', 1).split('/').length, 2)
})

test('only photos of a sensible size', () => {
  assert.equal(checkFocusPhoto({ name: 'a.jpg', size: 100, type: 'image/jpeg' }), null)
  assert.equal(checkFocusPhoto({ name: 'a.heic', size: 100, type: '' }), null)
  assert.ok(checkFocusPhoto({ name: 'a.pdf', size: 100, type: 'application/pdf' }))
  assert.ok(checkFocusPhoto({ name: 'a.jpg', size: 0, type: 'image/jpeg' }))
  assert.ok(checkFocusPhoto({ name: 'a.jpg', size: 11 * 1024 * 1024, type: 'image/jpeg' }))
})

test('overdue only while open and with a time', () => {
  const now = Date.parse('2026-11-28T12:00:00Z')
  assert.equal(isOverdue({ status: 'open', due_by: '2026-11-28T11:00:00Z' }, now), true)
  assert.equal(isOverdue({ status: 'open', due_by: '2026-11-28T13:00:00Z' }, now), false)
  assert.equal(isOverdue({ status: 'open', due_by: null }, now), false)
  assert.equal(isOverdue({ status: 'done', due_by: '2026-11-28T11:00:00Z' }, now), false)
})

test('finishing needs the after photo', () => {
  assert.ok(finishProblem({ post_path: null }))
  assert.equal(finishProblem({ post_path: 'a/post-1.jpg' }), null)
})

test('overdue wording', () => {
  assert.equal(overdueText(0), 'Overdue by less than an hour')
  assert.equal(overdueText(1), 'Overdue by 1 hour')
  assert.equal(overdueText(5), 'Overdue by 5 hours')
  assert.equal(overdueText(72), 'Overdue by 3 days')
})
