import { useState } from 'react'
import { useLoad, when } from '#/lib/format'
import { skipLabel } from '#/lib/crew/checklist'
import { supabase } from '#/lib/supabase'

type Part = {
  group_id: string
  section: string | null
  name: string
  tasks_planned: number
  tasks_done: number
  tasks_skipped: number
  before_photos: number
  after_photos: number
  first_at: string | null
  last_at: string | null
  minutes: number | null
  complete: boolean
  needs_photo: boolean
}
type Report = {
  status: string
  weekday: string
  planned_minutes: number | null
  checked_in_at: string | null
  first_activity: string | null
  last_activity: string | null
  span_minutes: number | null
  idle_minutes: number | null
  active_minutes: number | null
  overran_minutes: number | null
  totals: Record<string, number>
  parts: Part[]
  gaps: { from: string; to: string; minutes: number }[]
  skipped: { item_id: string; name: string; part: string | null; code: string | null; reason: string | null }[]
  method_changes: { item_id: string; name: string; part: string; from: string | null; to: string }[]
  flags: { code: string; text: string }[]
}

/**
 * The day's report for one visit: what was done, in what order, and when. Everything is worked out in the database
 * (`visit_day_report`); this only shows it. It hides itself for anyone the database will not tell (the client).
 */
export function DayReport({ jobId, refreshKey }: { jobId: string; refreshKey?: unknown }) {
  const [open, setOpen] = useState(false)
  const { data, error } = useLoad(async () => {
    const res = await supabase().rpc('visit_day_report', { p_job: jobId })
    if (res.error) throw new Error(res.error.message)
    return res.data as unknown as Report
  }, [jobId, refreshKey, open])

  if (error || !data) return null
  const t = data.totals ?? {}
  return (
    <section className="card p-3 print:border-0">
      <button type="button" className="flex min-h-[44px] w-full items-center justify-between text-left" aria-expanded={open} onClick={() => setOpen(!open)}>
        <span className="font-semibold">Day report</span>
        <span aria-hidden className={`text-ink-2 transition-transform ${open ? 'rotate-180' : ''}`}>
          ▾
        </span>
      </button>
      {open && (
        <div className="space-y-4 pt-2 text-sm">
          <dl className="grid grid-cols-2 gap-2">
            <Stat label="Planned" value={data.planned_minutes != null ? `${data.planned_minutes} min` : '—'} />
            <Stat label="Active" value={data.active_minutes != null ? `${data.active_minutes} min` : '—'} />
            <Stat label="Time with nothing recorded" value={data.idle_minutes != null ? `${data.idle_minutes} min` : '—'} />
            <Stat label="Tasks done" value={`${t.tasks_done ?? 0} of ${t.tasks_planned ?? 0}`} />
            <Stat label="Skipped" value={String(t.skipped ?? 0)} />
            <Stat label="Photos" value={`${t.photos_before ?? 0} before, ${t.photos_after ?? 0} after`} />
          </dl>
          <p className="text-xs text-ink-2">
            First activity {data.first_activity ? when(data.first_activity) : '—'} · last {data.last_activity ? when(data.last_activity) : '—'}
          </p>

          {data.flags.length > 0 && (
            <ul className="space-y-1">
              {data.flags.map((f) => (
                <li key={f.code} className="rounded-lg bg-alert-bg p-2 text-alert">
                  {f.text}
                </li>
              ))}
            </ul>
          )}

          <div>
            <h3 className="mb-1 font-semibold">Sequence of work</h3>
            <ol className="space-y-1">
              {data.parts.map((p) => (
                <li key={p.group_id} className="flex justify-between gap-2">
                  <span className="min-w-0">
                    {p.section ? `${p.section} › ` : ''}
                    {p.name}
                    <span className="block text-xs text-ink-2">
                      {p.tasks_done} of {p.tasks_planned} areas{p.tasks_skipped ? `, ${p.tasks_skipped} skipped` : ''} · {p.after_photos} after photo(s)
                      {p.needs_photo ? ' · needs an after photo' : ''}
                    </span>
                  </span>
                  <span className="shrink-0 text-xs text-ink-2">
                    {p.first_at ? when(p.first_at) : 'Not started'}
                    {p.minutes != null ? ` · ${p.minutes} min` : ''}
                  </span>
                </li>
              ))}
            </ol>
          </div>

          {data.gaps.length > 0 && (
            <div>
              <h3 className="mb-1 font-semibold">Time with nothing recorded</h3>
              <ul className="space-y-1 text-xs text-ink-2">
                {data.gaps.map((g) => (
                  <li key={g.from}>
                    {when(g.from)} to {when(g.to)}: {g.minutes} min
                  </li>
                ))}
              </ul>
            </div>
          )}

          {data.skipped.length > 0 && (
            <div>
              <h3 className="mb-1 font-semibold">Skipped</h3>
              <ul className="space-y-1">
                {data.skipped.map((s) => (
                  <li key={s.item_id}>
                    {s.name}
                    <span className="block text-xs text-ink-2">
                      {skipLabel(s.code)}
                      {s.reason ? `: ${s.reason}` : ''}
                    </span>
                  </li>
                ))}
              </ul>
            </div>
          )}

          {data.method_changes.length > 0 && (
            <div>
              <h3 className="mb-1 font-semibold">Method changed</h3>
              <ul className="space-y-1 text-xs text-ink-2">
                {data.method_changes.map((m) => (
                  <li key={m.item_id}>
                    {m.name}: {m.from ?? 'scheduled'} → {m.to}
                  </li>
                ))}
              </ul>
            </div>
          )}

          <p className="text-xs text-ink-2">Comparing before and after photos automatically is not built yet; the photos are listed per task for a person to compare.</p>
          <button type="button" className="btn btn-ghost text-sm print:hidden" onClick={() => window.print()}>
            Print
          </button>
        </div>
      )}
    </section>
  )
}

function Stat({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-lg bg-tint p-2">
      <dt className="text-xs text-ink-2">{label}</dt>
      <dd className="font-semibold">{value}</dd>
    </div>
  )
}
