import assert from 'node:assert/strict'
import { test } from 'node:test'
import { REMOVE_CHUNK, runStorageJob } from './storageJob.ts'
import type { DueFile, StorageJobDeps } from './storageJob.ts'

const photo = (n: number): DueFile => ({ kind: 'photo', id: `p${n}`, bucket: 'evidence', path: `job/area/${n}.jpg` })
const orphan = (n: number, bucket = 'claim-evidence'): DueFile => ({ kind: 'orphan', id: null, bucket, path: `o/${n}.pdf` })

/** A pretend database and storage: a queue of due files, and a record of what was removed and what the database was told. */
function fake(initial: DueFile[], opts: { failPaths?: Set<string> } = {}) {
  let queue = [...initial]
  const removedCalls: { bucket: string; paths: string[] }[] = []
  const finished: { photoIds: string[]; orphans: number; failed: number }[] = []
  const deps: StorageJobDeps = {
    async due(limit) { return queue.slice(0, limit) },
    async remove(bucket, paths) {
      removedCalls.push({ bucket, paths })
      const failed = paths.filter((p) => opts.failPaths?.has(p))
      const removed = paths.filter((p) => !failed.includes(p))
      return { removed, failed }
    },
    async finish(photoIds, orphans, failed) {
      finished.push({ photoIds, orphans, failed })
      // like the database: a removed photo is no longer due; an orphan is gone from storage so no longer found
      const gone = new Set(removedCalls.flatMap((c) => c.paths.filter((p) => !opts.failPaths?.has(p)).map((p) => `${c.bucket}/${p}`)))
      queue = queue.filter((f) => !gone.has(`${f.bucket}/${f.path}`))
    },
  }
  return { deps, removedCalls, finished }
}

test('nothing due: nothing is called', async () => {
  const { deps, removedCalls, finished } = fake([])
  assert.deepEqual(await runStorageJob(deps), { photos: 0, orphans: 0, failed: 0, rounds: 0 })
  assert.equal(removedCalls.length, 0); assert.equal(finished.length, 0)
})

test('photos and orphans are removed from their own buckets and the database is told which', async () => {
  const { deps, removedCalls, finished } = fake([photo(1), orphan(1), photo(2), orphan(2, 'brief-sources')])
  const r = await runStorageJob(deps)
  assert.deepEqual(r, { photos: 2, orphans: 2, failed: 0, rounds: 1 })
  assert.deepEqual(removedCalls.map((c) => c.bucket).sort(), ['brief-sources', 'claim-evidence', 'evidence'])
  assert.deepEqual(finished, [{ photoIds: ['p1', 'p2'], orphans: 2, failed: 0 }])
})

test('files are removed in chunks the storage API accepts', async () => {
  const many = Array.from({ length: REMOVE_CHUNK * 2 + 5 }, (_, i) => photo(i))
  const { deps, removedCalls } = fake(many)
  const r = await runStorageJob(deps, { batch: 500 })
  assert.equal(r.photos, many.length)
  assert.deepEqual(removedCalls.map((c) => c.paths.length), [REMOVE_CHUNK, REMOVE_CHUNK, 5])
})

test('a file that could not be removed is reported, its photo is not marked, and the rest still go', async () => {
  const { deps, finished } = fake([photo(1), photo(2), orphan(1)], { failPaths: new Set(['job/area/2.jpg']) })
  const r = await runStorageJob(deps)
  assert.deepEqual(r, { photos: 1, orphans: 1, failed: 1, rounds: 1 })
  assert.deepEqual(finished[0], { photoIds: ['p1'], orphans: 1, failed: 1 })
})

test('failing files at the front of the queue do not hold up the ones behind them', async () => {
  const files = [...Array.from({ length: 3 }, (_, i) => photo(i)), ...Array.from({ length: 4 }, (_, i) => photo(10 + i))]
  const failing = new Set(['job/area/0.jpg', 'job/area/1.jpg', 'job/area/2.jpg'])
  const { deps } = fake(files, { failPaths: failing })
  const r = await runStorageJob(deps, { batch: 3, maxRounds: 10 })
  assert.deepEqual(r, { photos: 4, orphans: 0, failed: 3, rounds: 3 })
})

test('it does not try the same failing files again and again in one run', async () => {
  const all = new Set(['job/area/1.jpg', 'job/area/2.jpg'])
  const { deps, removedCalls } = fake([photo(1), photo(2)], { failPaths: all })
  const r = await runStorageJob(deps, { maxRounds: 10 })
  assert.deepEqual(r, { photos: 0, orphans: 0, failed: 2, rounds: 1 })
  assert.equal(removedCalls.length, 1)
})

test('it works through more than one batch, and stops at the round limit (the rest waits for tomorrow)', async () => {
  const files = Array.from({ length: 25 }, (_, i) => photo(i))
  const a = fake(files)
  assert.deepEqual(await runStorageJob(a.deps, { batch: 10, maxRounds: 10 }), { photos: 25, orphans: 0, failed: 0, rounds: 3 })
  const b = fake(files)
  const r = await runStorageJob(b.deps, { batch: 10, maxRounds: 2 })
  assert.deepEqual(r, { photos: 20, orphans: 0, failed: 0, rounds: 2 })
})

test('a database error stops the job and is not hidden', async () => {
  const deps: StorageJobDeps = { due: async () => { throw new Error('database unavailable') }, remove: async () => ({ removed: [], failed: [] }), finish: async () => {} }
  await assert.rejects(runStorageJob(deps), /database unavailable/)
})
