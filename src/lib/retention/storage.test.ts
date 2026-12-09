import assert from 'node:assert/strict'
import { test } from 'node:test'
import { handleStorage, jobFromClient } from './storage.server.ts'
import type { ServiceClient } from './storage.server.ts'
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

function fakeClient(over: { due?: unknown; dueError?: string; removeError?: string; finishError?: string } = {}) {
  const calls = { rpc: [] as { name: string; args: Record<string, unknown> }[], removed: [] as { bucket: string; paths: string[] }[] }
  const db: ServiceClient = {
    rpc: async (name, args) => {
      calls.rpc.push({ name, args })
      if (name === 'worker_storage_due') return over.dueError ? { data: null, error: { message: over.dueError } } : { data: over.due ?? [], error: null }
      return { data: null, error: over.finishError ? { message: over.finishError } : null }
    },
    storage: { from: (bucket) => ({ remove: async (paths) => (calls.removed.push({ bucket, paths }), { error: over.removeError ? { message: over.removeError } : null }) }) },
  }
  return { db, calls }
}

test('the job asks the database what is due, by the worker function, with the limit', async () => {
  const { db, calls } = fakeClient({ due: [{ kind: 'photo', id: 'e1', bucket: 'evidence', path: 'j/a/p.jpg' }, { kind: 'orphan', id: null, bucket: 'claim-evidence', path: 'v/c/x.pdf' }] })
  const rows = await jobFromClient(db).due(25)
  assert.deepEqual(calls.rpc, [{ name: 'worker_storage_due', args: { p_limit: 25 } }])
  assert.deepEqual(rows, [{ kind: 'photo', id: 'e1', bucket: 'evidence', path: 'j/a/p.jpg' }, { kind: 'orphan', id: null, bucket: 'claim-evidence', path: 'v/c/x.pdf' }])
  assert.deepEqual(await jobFromClient(fakeClient({ due: null }).db).due(5), [])
})

test('a database error on the due list stops the job rather than looking like nothing is due', async () => {
  await assert.rejects(() => jobFromClient(fakeClient({ dueError: 'permission denied' }).db).due(5), /permission denied/)
})

test('removing is by bucket and paths; a failed call marks every path as failed so it is tried again, and success marks them all removed', async () => {
  const ok = fakeClient()
  assert.deepEqual(await jobFromClient(ok.db).remove('evidence', ['a', 'b']), { removed: ['a', 'b'], failed: [] })
  assert.deepEqual(ok.calls.removed, [{ bucket: 'evidence', paths: ['a', 'b'] }])
  assert.deepEqual(await jobFromClient(fakeClient({ removeError: 'storage down' }).db).remove('evidence', ['a', 'b']), { removed: [], failed: ['a', 'b'] })
})

test('finishing tells the database which photos are gone, how many orphans, and how many failed; an error is not swallowed', async () => {
  const { db, calls } = fakeClient()
  await jobFromClient(db).finish(['e1', 'e2'], 3, 1)
  assert.deepEqual(calls.rpc, [{ name: 'worker_storage_finish', args: { p_photo_ids: ['e1', 'e2'], p_orphans: 3, p_failed: 1 } }])
  await assert.rejects(() => jobFromClient(fakeClient({ finishError: 'boom' }).db).finish([], 0, 0), /boom/)
})
