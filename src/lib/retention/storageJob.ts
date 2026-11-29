// The storage job's logic: ask the database what is due, remove those files, say what was removed. Pure, with the three calls passed in, so it can be
// tested without a network. The database decides what is due (only for retention rules that are switched on), so this never chooses what to remove.

export type DueFile = { kind: 'photo' | 'orphan'; id: string | null; bucket: string; path: string }

export type StorageJobDeps = {
  /** Up to `limit` files due for removal. */
  due: (limit: number) => Promise<DueFile[]>
  /** Remove files from one bucket. `removed` includes a file that was already gone; `failed` is what could not be removed (so it is tried again next run). */
  remove: (bucket: string, paths: string[]) => Promise<{ removed: string[]; failed: string[] }>
  /** Tell the database: these photos' files are gone, this many orphans were removed, this many could not be. */
  finish: (photoIds: string[], orphans: number, failed: number) => Promise<void>
}

export type StorageJobResult = { photos: number; orphans: number; failed: number; rounds: number }

/** The storage API removes a limited number of files per call. */
export const REMOVE_CHUNK = 100

/**
 * Work through what is due, a batch at a time, until nothing is due, or `maxRounds` is reached (the rest waits for tomorrow). A file that could not be
 * removed is set aside for the rest of the run, so it is not tried again and again, and each request asks for that many extra so a handful of
 * failing files at the front of the queue can never hold up the ones behind them.
 */
export async function runStorageJob(deps: StorageJobDeps, opts: { batch?: number; maxRounds?: number } = {}): Promise<StorageJobResult> {
  const batch = opts.batch ?? 500
  const maxRounds = opts.maxRounds ?? 10
  const total: StorageJobResult = { photos: 0, orphans: 0, failed: 0, rounds: 0 }
  const setAside = new Set<string>()
  for (let round = 0; round < maxRounds; round++) {
    const files = (await deps.due(batch + setAside.size)).filter((f) => !setAside.has(`${f.bucket}/${f.path}`)).slice(0, batch)
    if (files.length === 0) break
    total.rounds += 1
    const byBucket = new Map<string, DueFile[]>()
    for (const f of files) byBucket.set(f.bucket, [...(byBucket.get(f.bucket) ?? []), f])
    const gone = new Set<string>()
    let failed = 0
    for (const [bucket, list] of byBucket) {
      for (let i = 0; i < list.length; i += REMOVE_CHUNK) {
        const chunk = list.slice(i, i + REMOVE_CHUNK)
        const res = await deps.remove(bucket, chunk.map((f) => f.path))
        for (const p of res.removed) gone.add(`${bucket}/${p}`)
        for (const p of res.failed) setAside.add(`${bucket}/${p}`)
        failed += res.failed.length
      }
    }
    const removed = files.filter((f) => gone.has(`${f.bucket}/${f.path}`))
    const photoIds = removed.filter((f) => f.kind === 'photo' && f.id).map((f) => f.id as string)
    const orphans = removed.filter((f) => f.kind === 'orphan').length
    await deps.finish(photoIds, orphans, failed)
    total.photos += photoIds.length
    total.orphans += orphans
    total.failed += failed
  }
  return total
}
