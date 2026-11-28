import assert from 'node:assert/strict'
import { test } from 'node:test'
import { leaveProblem, leaveResultText, leaveText, parseCsv, rollingText, rotaRowsFromCsv, rotaTemplate, slotsByDay, toggleDay } from './rota.ts'

test('csv cells: quotes, doubled quotes, commas inside quotes, CRLF, BOM', () => {
  assert.deepEqual(parseCsv('a,b\r\n"x, y","say ""hi"""\r\n'), [['a', 'b'], ['x, y', 'say "hi"']])
  assert.deepEqual(parseCsv('﻿a,b\n1,2'), [['a', 'b'], ['1', '2']])
  assert.deepEqual(parseCsv('a;b\n1;2'), [['a', 'b'], ['1', '2']], 'a semicolon file (some spreadsheets) works')
  assert.deepEqual(parseCsv('a\tb\n1\t2'), [['a', 'b'], ['1', '2']], 'and a tab-separated one')
  assert.deepEqual(parseCsv('a,b\n"line\nbreak",2'), [['a', 'b'], ['line\nbreak', '2']])
})

test('a rota file becomes rows with the line they came from', () => {
  const r = rotaRowsFromCsv('Site, Day ,E-mail,Role\r\nGym,Monday,a@x.com,lead\r\n\r\nGym,tue,b@x.com,\r\n')
  assert.equal(r.problem, null)
  assert.deepEqual(r.rows, [
    { line: 2, site: 'Gym', weekday: 'Monday', email: 'a@x.com', role: 'lead' },
    { line: 4, site: 'Gym', weekday: 'tue', email: 'b@x.com', role: '' },
  ])
})

test('the role column is optional, and other headers are matched loosely', () => {
  const r = rotaRowsFromCsv('location,day of week,email address\nGym,fri,a@x.com')
  assert.equal(r.problem, null); assert.equal(r.rows[0]!.role, '')
})

test('a file that cannot be used says why', () => {
  assert.match(rotaRowsFromCsv('').problem!, /empty/)
  assert.match(rotaRowsFromCsv('site,weekday\nGym,mon').problem!, /Missing: email/)
  assert.match(rotaRowsFromCsv('name,thing\nx,y').problem!, /Missing: site, weekday, email/)
  assert.match(rotaRowsFromCsv('site,weekday,email\n').problem!, /no rows/)
  const many = 'site,weekday,email\n' + Array.from({ length: 501 }, () => 'a,mon,b@x.com').join('\n')
  assert.match(rotaRowsFromCsv(many).problem!, /at most 500/)
  assert.match(rotaRowsFromCsv('site,weekday,email\n' + 'x'.repeat(300_000)).problem!, /too big/)
})

test('the template is a file the importer accepts', () => {
  const r = rotaRowsFromCsv(rotaTemplate())
  assert.equal(r.problem, null); assert.equal(r.rows.length, 2)
})

test('slots are grouped by weekday in the order given, ignoring junk', () => {
  const g = slotsByDay([{ weekday: 'mon', id: 1 }, { weekday: 'tue', id: 2 }, { weekday: 'mon', id: 3 }, { weekday: 'xyz', id: 4 }])
  assert.deepEqual(g.mon.map((s) => s.id), [1, 3]); assert.deepEqual(g.tue.map((s) => s.id), [2]); assert.equal(g.sun.length, 0)
})

test('rolling in words', () => {
  assert.match(rollingText(0), /Not rolling/)
  assert.match(rollingText(1), /1 week ahead/)
  assert.match(rollingText(4), /4 weeks ahead/)
})

test('leave is checked before it is sent', () => {
  assert.equal(leaveProblem('2026-12-07', '2026-12-11'), null)
  assert.equal(leaveProblem('2026-12-07', '2026-12-07'), null)
  assert.match(leaveProblem('', '2026-12-07')!, /first and last/)
  assert.match(leaveProblem('2026-12-11', '2026-12-07')!, /cannot be before/)
  assert.match(leaveProblem('2026-01-01', '2027-01-03')!, /at most a year/)
  assert.equal(leaveProblem('2026-01-01', '2027-01-01'), null)
})

test('leave and what it did, in words', () => {
  assert.equal(leaveText('2026-12-07', '2026-12-07'), 'Mon 7 Dec')
  assert.equal(leaveText('2026-12-07', '2026-12-11'), 'Mon 7 Dec to Fri 11 Dec')
  assert.match(leaveResultText(0), /No visits needed changing/)
  assert.match(leaveResultText(1), /1 visit now needs a cleaner/)
  assert.match(leaveResultText(3), /3 visits now need a cleaner/)
})

test('switching a weekday on or off keeps week order', () => {
  assert.deepEqual(toggleDay(['wed', 'mon'], 'tue'), ['mon', 'tue', 'wed'])
  assert.deepEqual(toggleDay(['mon', 'tue'], 'mon'), ['tue'])
  assert.deepEqual(toggleDay([], 'sun'), ['sun'])
})
