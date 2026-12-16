import { useEffect, useState } from 'react'
import { supabase } from '#/lib/supabase'

export type EvidenceRow = { id: string; area_id: string; kind: string; storage_path: string; within_geofence: boolean | null; created_at: string; file_removed_at?: string | null }

/** Signed URLs for a set of evidence rows (the bucket is private). */
export function useSignedUrls(rows: EvidenceRow[] | undefined): Record<string, string> {
  const [urls, setUrls] = useState<Record<string, string>>({})
  const key = (rows ?? []).filter((r) => !r.file_removed_at).map((r) => r.storage_path).join('|')
  useEffect(() => {
    // A photo whose file was removed under the retention schedule has nothing to open.
    // Only photos not yet signed are asked for, and earlier links are kept as they are: a new link for every photo each time
    // one is added made the phone download them all again.
    const paths = (rows ?? []).filter((r) => !r.file_removed_at).map((r) => r.storage_path)
    const missing = paths.filter((p) => !urls[p])
    if (missing.length === 0) return
    let live = true
    supabase()
      .storage.from('evidence')
      .createSignedUrls(missing, 3600)
      .then(({ data }) => {
        if (!live) return
        const add: Record<string, string> = {}
        for (const d of data ?? []) if (d.path && d.signedUrl) add[d.path] = d.signedUrl
        if (Object.keys(add).length > 0) setUrls((prev) => ({ ...prev, ...add }))
      })
    return () => {
      live = false
    }
  }, [key])
  return urls
}

export function PhotoStrip({ rows, urls }: { rows: EvidenceRow[]; urls: Record<string, string> }) {
  if (rows.length === 0) return <p className="text-sm text-ink-2">No photos.</p>
  return (
    <div className="flex gap-2 overflow-x-auto pb-1">
      {rows.map((r) =>
        r.file_removed_at ? (
          <div key={r.id} className="flex size-24 shrink-0 flex-col items-center justify-center rounded-lg border border-dashed border-line p-1 text-center text-[11px] text-ink-2">
            <span className="font-semibold">{r.kind === 'photo_before' ? 'Before' : 'After'}</span>
            <span>Photo removed under the retention schedule</span>
          </div>
        ) : (
          <a key={r.id} href={urls[r.storage_path]} target="_blank" rel="noreferrer" className="relative shrink-0">
            {urls[r.storage_path] ? (
              <img src={urls[r.storage_path]} alt={r.kind === 'photo_before' ? 'Before' : 'After'} className="size-24 rounded-lg object-cover" loading="lazy" decoding="async" />
            ) : (
              <div className="size-24 rounded-lg bg-line" />
            )}
            <span className="absolute bottom-1 left-1 rounded bg-ink/70 px-1.5 text-[10px] font-semibold text-white">
              {r.kind === 'photo_before' ? 'Before' : 'After'}
              {r.within_geofence === false ? ' · off site' : ''}
            </span>
          </a>
        ),
      )}
    </div>
  )
}
