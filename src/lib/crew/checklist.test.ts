import assert from 'node:assert/strict'
import { test } from 'node:test'
import { bySection, remaining, skipLabel, suggestSkipCode, taskState } from './checklist.ts'

test('a task is done only with every area ticked and an after photo', () => {
  assert.equal(taskState(0, 5, 0), 'todo')
  assert.equal(taskState(2, 5, 0), 'in_progress')
  assert.equal(taskState(0, 5, 1), 'in_progress')
  assert.equal(taskState(5, 5, 0), 'needs_photo')
  assert.equal(taskState(5, 5, 1), 'done')
  assert.equal(taskState(0, 0, 0), 'todo')
})

test('tasks are grouped by section in schedule order, with progress', () => {
  const t = (section: string, id: string, state: 'done' | 'todo') => ({ section, id, name: id, state })
  const blocks = bySection([t('Male', 'a', 'done'), t('Male', 'b', 'done'), t('Female', 'c', 'done'), t('Female', 'd', 'todo')])
  assert.deepEqual(blocks.map((b) => [b.section, b.done, b.tasks.length, b.complete]), [['Male', 2, 2, true], ['Female', 1, 2, false]])
})

test('what is left says what each task needs', () => {
  const left = remaining([
    { section: 'S', id: 'a', name: 'A', state: 'done' as const },
    { section: 'S', id: 'b', name: 'B', state: 'needs_photo' as const },
    { section: 'S', id: 'c', name: 'C', state: 'todo' as const },
  ])
  assert.deepEqual(left.map((l) => [l.task.id, l.needs]), [['b', 'Take an after photo'], ['c', 'Not started']])
})

test('a skip reason is read from the crew\'s words', () => {
  assert.equal(suggestSkipCode('Move to tomorrow'), 'next_visit')
  assert.equal(suggestSkipCode('Studio closed for a class'), 'not_accessible')
  assert.equal(suggestSkipCode('hoover is broken'), 'equipment_fault')
  assert.equal(suggestSkipCode('Wet floor, unsafe'), 'safety')
  assert.equal(suggestSkipCode('no time left'), 'out_of_time')
  assert.equal(suggestSkipCode('already clean'), 'not_needed')
  assert.equal(suggestSkipCode('no chemicals left'), 'supplies')
  assert.equal(suggestSkipCode('whatever'), null)
  assert.equal(suggestSkipCode('  '), null)
  assert.equal(skipLabel('next_visit'), 'Do it on the next visit')
  assert.equal(skipLabel(null), 'Not recorded')
})
