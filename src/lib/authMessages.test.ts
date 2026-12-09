import assert from 'node:assert/strict'
import { test } from 'node:test'
import { friendlyAuthMessage } from './authMessages.ts'

test('the email limit says it is not the person\'s doing and points to a password', () => {
  for (const m of ['email rate limit exceeded', 'Email rate limit exceeded', 'over_email_send_rate_limit', 'Too many requests']) {
    const p = friendlyAuthMessage(m)
    assert.equal(p.limited, true, m)
    assert.match(p.text, /not your fault/)
    assert.match(p.text, /password/)
  }
})

test('a cooldown says how long to wait and is not the limit', () => {
  const p = friendlyAuthMessage('For security purposes, you can only request this after 42 seconds.')
  assert.equal(p.limited, false)
  assert.match(p.text, /42 seconds/)
})

test('anything else is passed through', () => {
  assert.deepEqual(friendlyAuthMessage('Signups not allowed for otp'), { limited: false, text: 'Signups not allowed for otp' })
})
