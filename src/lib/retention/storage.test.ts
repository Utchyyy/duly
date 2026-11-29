import assert from 'node:assert/strict'
import { test } from 'node:test'
import { handleStorage } from './storage.server.ts'
import type { StorageJobDeps } from './storageJob.ts'

const req = (secret?: string) => new Request('https://app.test/api/retention/storage', { method: 'POST', headers: secret ? { authorization: `Bearer ${secret}` } : {} })
const idle: StorageJobDeps = { due: async () => [], remove: async () => ({ removed: [], failed: [] }), finish: async () => {} }

test('without a CRON_SECRET the endpoint is not configured, and nobody gets in', async () => {
  assert.equal((await handleStorage(req('x'), {}, idle)).status, 503)
})

test('without the right secret it says unauthorised and runs nothing', async () => {
  let called = 0
  const deps: StorageJobDeps = { ...idle, due: async () => { called += 1; return [] } }
  assert.equal((await handleStorage(req(), { CRON_SECRET: 'right' }, deps)).status, 401)
  assert.equal((await handleStorage(req('wrong'), { CRON_SECRET: 'right' }, deps)).status, 401)
  assert.equal(called, 0)
})

test('with the right secret it runs the job and reports what it did', async () => {
  const deps: StorageJobDeps = {
    due: async (limit) => (limit > 0 ? [] : []),
    remove: async () => ({ removed: [], failed: [] }),
    finish: async () => {},
  }
  const res = await handleStorage(req('right'), { CRON_SECRET: 'right' }, deps)
  assert.equal(res.status, 200)
  assert.deepEqual(await res.json(), { configured: true, photos: 0, orphans: 0, failed: 0, rounds: 0 })
})

test('a failing job is a 500 with no details in the answer', async () => {
  const deps: StorageJobDeps = { ...idle, due: async () => { throw new Error('secret detail: db host') } }
  const res = await handleStorage(req('right'), { CRON_SECRET: 'right' }, deps)
  assert.equal(res.status, 500)
  assert.deepEqual(await res.json(), { error: 'job failed' })
})

test('without the service key, and no test deps, it is not configured', async () => {
  assert.equal((await handleStorage(req('right'), { CRON_SECRET: 'right' })).status, 503)
})
