import { useState } from 'react'
import { useLoad, when } from '#/lib/format'
import { skipLabel } from '#/lib/crew/checklist'
import { supabase } from '#/lib/supabase'
import { METHOD_LABEL } from '#/lib/workplan'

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
  est_minutes: number | null
  assumed_minutes: number | null
  complete: boolean
  needs_photo: boolean
}
type Report = {
  status: string
  weekday: string
  planned_minutes: number | null
  start_at: string | null
  start_basis: 'check_in' | 'first_activity' | null
  end_at: string | null
  end_basis: 'check_out' | 'last_activity' | null
  ended: boolean
  assumed_work_minutes: number | null
  overran_minutes: number | null
  balance: {
    by_method: { method: string; assumed_minutes: number; share_pct: number | null }[]
    longest_run: { method: string; assumed_minutes: number; areas: number } | null
  }
  totals: Record<string, number>
  parts: Part[]
  skipped: { item_id: string; name: string; part: string | null; code: string | null; reason: string | null }[]
  method_changes: { item_id: string; name: string; part: string; from: string | null; to: string }[]
  flags: { code: string; text: string }[]
}

/** 380 minutes as "6 h 20 min". */
function hours(min: number | null | undefined): string {
  if (min == null) return '—'
  const h = Math.floor(min / 60)
  const m = Math.round(min % 60)
  return h > 0 ? `${h} h ${m} min` : `${m} min`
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
            <Stat label={data.ended ? 'Assumed work hours' : 'Assumed work hours so far'} value={hours(data.assumed_work_minutes)} />
            <Stat label="Planned by the vendor" value={hours(data.planned_minutes)} />
            <Stat label="Areas done" value={`${t.tasks_done ?? 0} of ${t.tasks_planned ?? 0}`} />
            <Stat label="Skipped" value={String(t.skipped ?? 0)} />
            <Stat label="Photos" value={`${t.photos_before ?? 0} before, ${t.photos_after ?? 0} after`} />
          </dl>
          <p className="text-xs text-ink-2">
            From {data.start_at ? when(data.start_at) : '—'} ({data.start_basis === 'check_in' ? 'check-in' : 'first thing recorded'}) to {data.end_at ? when(data.end_at) : '—'} (
            {data.end_basis === 'check_out' ? 'end of work' : 'last thing recorded, work not ended yet'}). These hours are assumed: every minute between start and finish counts as work. The
            time between ticks is not rest, because areas are often ticked in batches.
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
            <h3 className="mb-1 font-semibold">How the time is shared across the work</h3>
            <p className="mb-1 text-xs text-ink-2">The total is split across what was done using the vendor's own minutes for each area and method, not the moments of ticking.</p>
            <ol className="space-y-2">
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
                  <span className="shrink-0 text-right text-xs text-ink-2">
                    {p.assumed_minutes != null ? <span className="block font-semibold text-ink">~{hours(p.assumed_minutes)}</span> : null}
                    {p.est_minutes != null ? `${p.est_minutes} min planned` : 'Not started'}
                  </span>
                </li>
              ))}
            </ol>
          </div>

          {data.balance.by_method.length > 0 && (
            <div>
              <h3 className="mb-1 font-semibold">Work balance by method</h3>
              <ul className="space-y-1">
                {data.balance.by_method.map((m) => (
                  <li key={m.method}>
                    <div className="flex justify-between text-xs">
                      <span className="font-semibold capitalize">{METHOD_LABEL[m.method as keyof typeof METHOD_LABEL] ?? m.method}</span>
                      <span className="text-ink-2">
                        ~{hours(m.assumed_minutes)}
                        {m.share_pct != null ? ` · ${m.share_pct}%` : ''}
                      </span>
                    </div>
                    <div className="h-2 rounded-full bg-line" aria-hidden>
                      <div className="h-2 rounded-full bg-primary" style={{ width: `${Math.min(100, m.share_pct ?? 0)}%` }} />
                    </div>
                  </li>
                ))}
              </ul>
              {data.balance.longest_run && (
                <p className="mt-2 text-xs text-ink-2">
                  Longest run on one method, in the order areas were ticked: {METHOD_LABEL[data.balance.longest_run.method as keyof typeof METHOD_LABEL] ?? data.balance.longest_run.method}, about{' '}
                  {hours(data.balance.longest_run.assumed_minutes)} across {data.balance.longest_run.areas} area(s). This describes the physical mix of the day; it is not a judgement.
                </p>
              )}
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
