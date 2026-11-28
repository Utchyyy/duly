import { Link, createFileRoute } from '@tanstack/react-router'
import { useState } from 'react'
import { Empty } from '#/components/Shells'
import { Badge, ErrorNote, Loading, Section } from '#/components/ui'
import { RESULT_LABEL, auditItems, auditProblem, scoreText } from '#/lib/audit'
import type { AuditResult } from '#/lib/audit'
import { must, useLoad, when } from '#/lib/format'
import { rangeDates } from '#/lib/measures'
import type { RangeKey } from '#/lib/measures'
import { supabase } from '#/lib/supabase'
import { useVendor } from '#/lib/vendor'

export const Route = createFileRoute('/pro/quality')({ component: ProQuality })

type Marks = Record<string, { result: AuditResult | null; note: string }>

function ProQuality() {
  const vendor = useVendor()!
  const [range, setRange] = useState<RangeKey>('30')
  const [open, setOpen] = useState<string | null>(null)
  const { data, error, reload } = useLoad(async () => {
    const db = supabase()
    const { from, to } = rangeDates(Number(range))
    const [jobs, audits] = await Promise.all([
      db
        .from('jobs')
        .select('id, status, scheduled_start, site:sites(name, town)')
        .eq('vendor_org_id', vendor.id)
        .is('rework_of_issue', null)
        .in('status', ['completed', 'quality_verified', 'paid', 'disputed'])
        .gte('scheduled_start', from)
        .lt('scheduled_start', new Date(new Date(to).getTime() + 86400000).toISOString())
        .order('scheduled_start', { ascending: false }),
      db.rpc('vendor_quality_audits', { p_vendor: vendor.id, p_from: from, p_to: to }),
    ])
    return { jobs: must(jobs), audits: must(audits) }
  }, [vendor.id, range])

  if (error) return <ErrorNote message={error} />
  if (!data) return <Loading />
  const byJob = new Map(data.audits.map((a) => [a.job_id, a]))
  const scored = data.audits.filter((a) => a.score != null)
  const average = scored.length ? scored.reduce((n, a) => n + Number(a.score), 0) / scored.length : null

  return (
    <div className="space-y-8">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 className="text-3xl">Quality audits</h1>
          <p className="mt-1 max-w-2xl text-sm text-ink-2">
            Inspect a finished visit and mark each cleaning area pass or fail. Your Enterprise sees the score and the areas that failed, never your notes.
          </p>
        </div>
        <div className="flex gap-1" role="group" aria-label="Period">
          {(['30', '90'] as const).map((k) => (
            <button key={k} className={`btn text-sm ${range === k ? 'btn-primary' : 'btn-ghost'}`} aria-pressed={range === k} onClick={() => setRange(k)}>
              Last {k} days
            </button>
          ))}
        </div>
      </div>
      <div className="grid gap-3 sm:grid-cols-3">
        <div className="card p-4">
          <p className="text-sm text-ink-2">Average score</p>
          <p className="mt-1 font-display text-3xl">{scoreText(average)}</p>
        </div>
        <div className="card p-4">
          <p className="text-sm text-ink-2">Visits audited</p>
          <p className="mt-1 font-display text-3xl">
            {data.audits.length} of {data.jobs.length}
          </p>
        </div>
        <div className="card p-4">
          <p className="text-sm text-ink-2">Areas failed</p>
          <p className="mt-1 font-display text-3xl">{data.audits.reduce((n, a) => n + a.failed, 0)}</p>
        </div>
      </div>
      <Section title="Finished visits">
        {data.jobs.length === 0 ? (
          <Empty title="No finished visits in this period">Once a visit is complete you can audit it here.</Empty>
        ) : (
          <div className="space-y-2">
            {data.jobs.map((j) => {
              const a = byJob.get(j.id)
              return (
                <div key={j.id} className="card space-y-3 p-4">
                  <div className="flex flex-wrap items-center justify-between gap-3">
                    <div>
                      <p className="font-semibold">{when(j.scheduled_start)}</p>
                      <p className="text-sm text-ink-2">
                        {j.site?.name}, {j.site?.town}
                      </p>
                    </div>
                    <div className="flex flex-wrap items-center gap-3">
                      {a ? <Badge value={a.failed === 0 ? 'met' : 'not_met'}>{scoreText(a.score)}</Badge> : <Badge value="open">Not audited</Badge>}
                      <button className="btn btn-ghost text-sm" aria-expanded={open === j.id} onClick={() => setOpen(open === j.id ? null : j.id)}>
                        {open === j.id ? 'Close' : a ? 'Redo audit' : 'Audit'}
                      </button>
                      <Link to="/jobs/$jobId" params={{ jobId: j.id }} className="link-action text-sm font-semibold text-primary">
                        Visit
                      </Link>
                    </div>
                  </div>
                  {a?.note && <p className="text-sm text-ink-2">Your note: {a.note}</p>}
                  {open === j.id && (
                    <AuditForm
                      jobId={j.id}
                      initialNote={a?.note ?? ''}
                      onSaved={() => {
                        setOpen(null)
                        reload()
                      }}
                    />
                  )}
                </div>
              )
            })}
          </div>
        )}
      </Section>
    </div>
  )
}

function AuditForm({ jobId, initialNote, onSaved }: { jobId: string; initialNote: string; onSaved: () => void }) {
  const { data, error } = useLoad(async () => must(await supabase().rpc('quality_audit_areas', { p_job: jobId })), [jobId])
  const [marks, setMarks] = useState<Marks | null>(null)
  const [note, setNote] = useState(initialNote)
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)

  if (error) return <ErrorNote message={error} />
  if (!data) return <Loading />
  const current: Marks = marks ?? Object.fromEntries(data.map((r) => [r.item_id, { result: (r.result as AuditResult | null) ?? null, note: r.note ?? '' }]))
  const set = (id: string, patch: Partial<Marks[string]>) => setMarks({ ...current, [id]: { ...current[id]!, ...patch } })

  async function save() {
    const p = auditProblem(current)
    if (p) return setProblem(p)
    setBusy(true)
    setProblem(null)
    const { error: err } = await supabase().rpc('record_quality_audit', { p_job: jobId, p_items: auditItems(current), p_note: note.trim() || undefined })
    setBusy(false)
    if (err) return setProblem(err.message)
    onSaved()
  }

  return (
    <div className="space-y-3 border-t border-line pt-3">
      <ul className="space-y-3">
        {data.map((r) => (
          <li key={r.item_id} className="space-y-2">
            <p className="text-sm font-medium">
              {r.item_name}
              {r.group_name && <span className="font-normal text-ink-2"> · {r.group_name}</span>}
            </p>
            <div className="flex flex-wrap gap-1" role="group" aria-label={`Result for ${r.item_name}`}>
              {(['pass', 'fail', 'na'] as const).map((k) => (
                <button key={k} className={`btn text-sm ${current[r.item_id]?.result === k ? 'btn-primary' : 'btn-ghost'}`} aria-pressed={current[r.item_id]?.result === k} onClick={() => set(r.item_id, { result: k })}>
                  {RESULT_LABEL[k]}
                </button>
              ))}
            </div>
            {current[r.item_id]?.result === 'fail' && (
              <input className="field" aria-label={`Note for ${r.item_name}`} placeholder="What was wrong (for you, not shown to the Enterprise)" maxLength={1000} value={current[r.item_id]?.note ?? ''} onChange={(e) => set(r.item_id, { note: e.target.value })} />
            )}
          </li>
        ))}
      </ul>
      <textarea className="field min-h-[88px] py-2" aria-label="Overall note" placeholder="Overall note (for you, not shown to the Enterprise)" maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)} />
      <ErrorNote message={problem} />
      <button className="btn btn-primary" disabled={busy} onClick={() => void save()}>
        {busy ? 'Saving…' : 'Save audit'}
      </button>
    </div>
  )
}
