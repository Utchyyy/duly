import assert from 'node:assert/strict'
import { test } from 'node:test'
import { pickVendor, vendorChoices } from './vendorChoice.ts'

const m = (org_id: string, name: string, role: string, kind = 'vendor') => ({ org_id, role, org: { id: org_id, name, kind } })

test('every vendor a person is an admin or dispatcher of is a choice, once, in the order they joined', () => {
  const ms = [m('o1', 'SBFM', 'vendor_admin'), m('o2', 'SBM', 'vendor_admin'), m('o1', 'SBFM', 'dispatcher')]
  assert.deepEqual(vendorChoices(ms), [{ id: 'o1', name: 'SBFM', isAdmin: true }, { id: 'o2', name: 'SBM', isAdmin: true }])
})

test('a cleaner, a buyer or Duly staff is not a choice, and a dispatcher is not an admin', () => {
  const ms = [m('o1', 'SBFM', 'operative'), m('b1', 'Walk FM', 'owner', 'buyer'), m('d1', 'Duly', 'platform_admin', 'platform'), m('o2', 'SBM', 'dispatcher')]
  assert.deepEqual(vendorChoices(ms), [{ id: 'o2', name: 'SBM', isAdmin: false }])
})

test('an admin role wins over a dispatcher role in the same company, whichever came first', () => {
  assert.equal(vendorChoices([m('o1', 'SBFM', 'dispatcher'), m('o1', 'SBFM', 'vendor_admin')])[0]!.isAdmin, true)
})

test('the company shown is the one chosen, else the first; a choice they no longer have is ignored', () => {
  const ms = [m('o1', 'SBFM', 'vendor_admin'), m('o2', 'SBM', 'dispatcher')]
  assert.equal(pickVendor(ms, 'o2')!.name, 'SBM')
  assert.equal(pickVendor(ms, 'o2')!.isAdmin, false)
  assert.equal(pickVendor(ms, null)!.name, 'SBFM')
  assert.equal(pickVendor(ms, 'gone')!.name, 'SBFM')
})

test('someone in no vendor has no company', () => {
  assert.equal(pickVendor([m('b1', 'Walk FM', 'owner', 'buyer')], 'b1'), null)
  assert.equal(pickVendor([], null), null)
})
