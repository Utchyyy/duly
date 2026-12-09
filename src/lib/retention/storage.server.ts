import { createClient } from '@supabase/supabase-js'
import type { Database } from '../database.types.ts'
import { isAuthorised } from '../notifications/worker.server.ts'
import { supabaseConfig } from '../supabase.ts'
import { runStorageJob } from './storageJob.ts'
import type { StorageJobDeps } from './storageJob.ts'

type Env = Record<string, string | undefined>

/** The part of the Supabase client the job uses, so its calls can be tested against a stand-in. */
export type ServiceClient = {
  rpc: (name: 'worker_storage_due' | 'worker_storage_finish', args: Record<string, unknown>) => PromiseLike<{ data: unknown; error: { message: string } | null }>
  storage: { from: (bucket: string) => { remove: (paths: string[]) => PromiseLike<{ error: { message: string } | null }> } }
}

/** The three calls the storage job makes, over a service-role client: ask the database what is due, remove files, say what was removed. */
export function jobFromClient(db: ServiceClient): StorageJobDeps {
  return {
    async due(limit) {
      const { data, error } = await db.rpc('worker_storage_due', { p_limit: limit })
      if (error) throw new Error(error.message)
      return ((data ?? []) as { kind: string; id: string | null; bucket: string; path: string }[]).map((r) => ({ kind: r.kind as 'photo' | 'orphan', id: r.id, bucket: r.bucket, path: r.path }))
    },
    async remove(bucket, paths) {
      // A file that is already gone is not an error: removing it again simply returns nothing. Only a failed call counts as a failure.
      const { error } = await db.storage.from(bucket).remove(paths)
      return error ? { removed: [], failed: paths } : { removed: paths, failed: [] }
    },
    async finish(photoIds, orphans, failed) {
      const { error } = await db.rpc('worker_storage_finish', { p_photo_ids: photoIds, p_orphans: orphans, p_failed: failed })
      if (error) throw new Error(error.message)
    },
  }
}

/**
 * Server only. Called by a scheduler (see .github/workflows/retention-storage.yml) with the CRON_SECRET. Removes the files Duly's retention rules say are due
 * (old photos and files nothing refers to) with the service role, which is the only thing allowed to delete from storage, and reports what it did. It
 * removes nothing unless a rule in Admin → Data retention is switched on. `deps` is for tests.
 */
export async function handleStorage(request: Request, env: Env = process.env, deps?: StorageJobDeps): Promise<Response> {
  if (!env.CRON_SECRET) return Response.json({ error: 'not configured' }, { status: 503 })
  if (!isAuthorised(request.headers.get('authorization'), env.CRON_SECRET)) return Response.json({ error: 'unauthorised' }, { status: 401 })
  let job = deps
  if (!job) {
    const serviceKey = env.SUPABASE_SERVICE_ROLE_KEY
    if (!serviceKey) return Response.json({ error: 'not configured' }, { status: 503 })
    const db = createClient<Database>(supabaseConfig().url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } })
    job = jobFromClient(db as unknown as ServiceClient)
  }
  try {
    return Response.json({ configured: true, ...(await runStorageJob(job)) })
  } catch (error) {
    console.error('Storage job failed', error instanceof Error ? error.message : error)
    return Response.json({ error: 'job failed' }, { status: 500 })
  }
}
