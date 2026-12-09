import assert from 'node:assert/strict'
import { test } from 'node:test'
import { HOW_LONG, NOTICE_STATUS, WHAT_WE_HOLD, WHERE_IT_GOES, YOUR_RIGHTS, erasureStatusText, exportFileName, privacyContact, profileProblem } from './privacy.ts'

test('every part of the notice says something, and the notice is still marked as a draft until counsel signs it off', () => {
  for (const list of [WHAT_WE_HOLD, WHERE_IT_GOES, HOW_LONG] as Record<string, string>[][]) {
    assert.ok(list.length >= 5)
    for (const row of list) {
      const [name, text] = Object.values(row)
      assert.ok(name!.trim().length >= 5, `a missing name: ${JSON.stringify(row)}`)
      assert.ok(text!.trim().length >= 8, `an empty or tiny description: ${JSON.stringify(row)}`)
    }
  }
  assert.ok(YOUR_RIGHTS.length >= 4)
  assert.ok(YOUR_RIGHTS.some((r) => /Download my data/.test(r)) && YOUR_RIGHTS.some((r) => /erased/.test(r)) && YOUR_RIGHTS.some((r) => /Information Commissioner/.test(r)))
  assert.equal(NOTICE_STATUS, 'draft')
})

test('the notice says who sees invitations and vendors\' company documents', () => {
  const held = WHAT_WE_HOLD.map((w) => `${w.who} ${w.data}`).join(' ')
  assert.match(held, /invited before they have signed in/)
  assert.match(held, /every Enterprise on Duly can open these company documents/)
  assert.match(HOW_LONG.map((h) => h.data).join(' '), /Invitations not yet used/)
})

test('the notice does not invent a contact address', () => {
  assert.equal(privacyContact(), null)
})

test('the notice names every processor in the DPIA', () => {
  const text = WHERE_IT_GOES.map((w) => w.who).join(' ')
  for (const name of ['Supabase', 'Vercel', 'Resend', 'Anthropic', 'postcodes.io']) assert.ok(text.includes(name), name)
})

test('the profile form is checked before saving', () => {
  assert.equal(profileProblem('Sam Cleaner', '07123 456789'), null)
  assert.equal(profileProblem('Sam', ''), null)
  assert.equal(profileProblem('Sam', '+44 (0)1206 123456'), null)
  assert.match(profileProblem('  ', '')!, /Enter your name/)
  assert.match(profileProblem('x'.repeat(121), '')!, /too long/)
  assert.match(profileProblem('Sam', 'call me maybe')!, /digits/)
  assert.match(profileProblem('Sam', '1'.repeat(31))!, /too long/)
})

test('the download is named for the day', () => {
  assert.equal(exportFileName(new Date('2026-11-28T10:00:00Z')), 'duly-my-data-2026-11-28.json')
})

test('the person is told where their erasure request stands', () => {
  assert.equal(erasureStatusText(null), null)
  const open = erasureStatusText({ status: 'requested', requested_at: '2026-11-28T10:00:00Z', decided_at: null, decision_note: null })!
  assert.ok(open.open && /28 November 2026/.test(open.text))
  const no = erasureStatusText({ status: 'declined', requested_at: '2026-11-28T10:00:00Z', decided_at: '2026-11-29T10:00:00Z', decision_note: 'Add another owner first.' })!
  assert.ok(!no.open && /Add another owner first\./.test(no.text) && /ask again/.test(no.text))
  assert.ok(/withdrew/.test(erasureStatusText({ status: 'withdrawn', requested_at: '2026-11-28T10:00:00Z', decided_at: '2026-11-29T10:00:00Z', decision_note: null })!.text))
  assert.equal(erasureStatusText({ status: 'done', requested_at: '2026-11-28T10:00:00Z', decided_at: null, decision_note: null }), null)
})
