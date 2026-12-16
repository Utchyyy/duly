import { Link, createFileRoute } from '@tanstack/react-router'
import { useState } from 'react'
import { PhotoStrip, useSignedUrls } from '#/components/Evidence'
import type { EvidenceRow } from '#/components/Evidence'
import { BackLink } from '#/components/BackLink'
import { Gate } from '#/components/Gate'
import { PortalShell } from '#/components/Shells'
import { Issues } from '#/components/Issues'
import type { IssueArea, ReworkVisit } from '#/components/Issues'
import { WorkPlanView } from '#/components/WorkPlan'
import { Badge, ErrorNote, Loading, Section, Table } from '#/components/ui'
import { useAuth } from '#/lib/auth'
import { label, money, must, useLoad, when } from '#/lib/format'
import { backFallback, portalFor } from '#/lib/portal'
import { parseSchedule } from '#/lib/schedule'
import { supabase } from '#/lib/supabase'
import { useEnterprise } from '#/lib/useEnterprise'
import { DAY_FULL, METHOD_LABEL, dayOf, parseLegend, parsePlan, skippedOnDay, workForDay } from '#/lib/workplan'
import type { Day, VisitEdit } from '#/lib/workplan'

export const Route = createFileRoute('/jobs/$jobId')({
  head: () => ({ meta: [{ title: 'Clean · Duly' }] }),
  component: JobPage,
})

function JobPage() {
  return (
    <PortalShell wide>
      <Gate allowSignUp signInHeading="Sign in">
        <Job />
      </Gate>
    </PortalShell>
  )
}

function Job() {
  const { memberships } = useAuth()
  const enterprise = useEnterprise()
  const { jobId } = Route.useParams()
  const { data, error, reload } = useLoad(async () => {
    const db = supabase()
    const job = must(
      await db
        .from('jobs')
        .select(
          'id, status, scheduled_start, scheduled_end, value, currency, brief_id, brief_version, buyer_org_id, quote_id, rework_of_issue, vendor:organisations!jobs_vendor_org_id_fkey(name), site:sites(name, town, postcode)',
        )
        .eq('id', jobId)
        .single(),
    )
    const [version, events, evidence, results, payments, issues, workSchedule, planDay, planResults, reworkIssue, checkMode, canJudge, visitEdits] = await Promise.all([
      db.from('brief_versions').select('schedule').eq('brief_id', job.brief_id).eq('version', job.brief_version).single(),
      db.from('job_events').select('id, kind, at, within_geofence, data').eq('job_id', jobId).order('at'),
      db.from('evidence').select('id, area_id, kind, storage_path, within_geofence, created_at, file_removed_at').eq('job_id', jobId).order('created_at'),
      db.from('area_results').select('area_id, standard_id, done_by_operative, verdict').eq('job_id', jobId),
      db.from('payments').select('id, kind, amount, currency, status, due_at, note').eq('job_id', jobId).order('created_at'),
      db.from('issues').select('id, kind, description, status, resolution, created_at, raised_by, plan_label').eq('job_id', jobId).order('created_at'),
      job.quote_id ? db.from('work_schedules').select('plan, legend, status').eq('quote_id', job.quote_id).maybeSingle() : Promise.resolve({ data: null, error: null }),
      // The visit's weekday when the work schedule decides the check; null means the brief's standards apply.
      db.rpc('job_plan_day', { p_job: jobId }),
      db.from('plan_results').select('plan_item_id, done, done_at, verdict').eq('job_id', jobId),
      // A rework visit is for one complaint: the area it names is the whole checklist.
      job.rework_of_issue
        ? db.from('issues').select('id, kind, description, status, plan_label, plan_item_id, raised_by').eq('id', job.rework_of_issue).maybeSingle()
        : Promise.resolve({ data: null, error: null }),
      // 'plan': the schedule's areas are checked; 'photos': the schedule plans nothing today; 'standards': an older job with no schedule.
      db.rpc('job_check_mode', { p_job: jobId }),
      // Whether this person may judge the work: the Enterprise's staff and a Client site manager can; a Client viewer only sees the record.
      db.rpc('can_judge_job', { p_job: jobId }),
      // What the crew changed on the day: areas skipped (with why), reworded or added.
      db.from('visit_area_edits').select('kind, item_id, group_id, name, reason, method, reason_code').eq('job_id', jobId).order('created_at'),
    ])
    const issueIds = must(issues).map((i) => i.id)
    const reworks = issueIds.length ? must(await db.from('jobs').select('id, status, scheduled_start, rework_of_issue').in('rework_of_issue', issueIds)) : []
    const { data: me } = await db.auth.getUser()
    return {
      job,
      schedule: parseSchedule(must(version).schedule),
      events: must(events),
      evidence: must(evidence) as EvidenceRow[],
      results: must(results),
      payments: must(payments),
      issues: must(issues),
      workSchedule: workSchedule.error ? null : workSchedule.data,
      planDay: planDay.error ? null : ((planDay.data as string | null) as Day | null),
      planResults: planResults.error ? [] : (planResults.data ?? []),
      reworkIssue: reworkIssue.error ? null : reworkIssue.data,
      mode: checkMode.error ? null : (checkMode.data as 'plan' | 'photos' | 'standards' | null),
      canJudge: canJudge.error ? false : Boolean(canJudge.data),
      visitEdits: (visitEdits.error ? [] : (visitEdits.data ?? [])) as VisitEdit[],
      reworks: reworks as ReworkVisit[],
      me: me.user?.id,
    }
  }, [jobId])
  const urls = useSignedUrls(data?.evidence)
  const [busy, setBusy] = useState(false)
  const [actionError, setActionError] = useState<string | null>(null)
  const [complaintArea, setComplaintArea] = useState<IssueArea | null>(null)
  const [reworkNote, setReworkNote] = useState('')

  if (error) return <ErrorNote message={error} />
  if (!data) return <Loading />
  const { job } = data
  const reviewing = job.status === 'completed' && data.canJudge
  const verdictOf = (area: string, std: string) => data.results.find((r) => r.area_id === area && r.standard_id === std)?.verdict ?? null
  // With a work schedule that plans something for this weekday, the planned cleaning areas are what the client checks.
  const groups = data.workSchedule && data.planDay ? workForDay(parsePlan(data.workSchedule.plan), data.planDay, data.reworkIssue?.plan_item_id, data.visitEdits) : null
  const skipped = data.workSchedule && data.planDay ? skippedOnDay(parsePlan(data.workSchedule.plan), data.planDay, data.visitEdits) : []
  const isRework = Boolean(job.rework_of_issue)
  const resultOf = (id: string) => data.planResults.find((r) => r.plan_item_id === id)
  const plannedIds = (groups ?? []).flatMap((g) => g.rows.map((r) => r.row.id))
  const planAllMet = plannedIds.length > 0 && plannedIds.every((id) => resultOf(id)?.verdict === 'met')
  const planAnyNotMet = plannedIds.some((id) => resultOf(id)?.verdict === 'not_met')

  async function setPlanVerdict(ids: string[], verdict: 'met' | 'not_met') {
    setActionError(null)
    const { error: err } = await supabase().from('plan_results').update({ verdict }).eq('job_id', jobId).in('plan_item_id', ids)
    if (err) setActionError(err.message)
    reload()
  }

  async function setVerdict(area: string, std: string, verdict: 'met' | 'not_met') {
    setActionError(null)
    const { error: err } = await supabase().from('area_results').update({ verdict }).eq('job_id', jobId).eq('area_id', area).eq('standard_id', std)
    if (err) setActionError(err.message)
    reload()
  }

  async function reviewRework(accepted: boolean) {
    setBusy(true)
    setActionError(null)
    const { error: err } = await supabase().rpc('review_rework', { p_job: jobId, p_accepted: accepted, p_note: reworkNote.trim() || undefined })
    setBusy(false)
    if (err) setActionError(err.message)
    setReworkNote('')
    reload()
  }

  async function approve() {
    setBusy(true)
    setActionError(null)
    const { error: err } = await supabase().rpc('approve_job', { p_job: jobId })
    setBusy(false)
    if (err) setActionError(err.message)
    reload()
  }

  const allJudged = data.results.length > 0 && data.results.every((r) => r.verdict)
  const anyNotMet = data.results.some((r) => r.verdict === 'not_met')

  return (
    <div className="mx-auto max-w-3xl space-y-8">
      <div>
        <BackLink fallback={backFallback(portalFor(memberships.map((m) => m.role), enterprise !== null))} />
        <div className="mt-2 flex flex-wrap items-center gap-3">
          <h1 className="text-3xl">{when(job.scheduled_start)}</h1>
          <Badge value={job.status} />
        </div>
        <p className="mt-1 text-ink-2">
          {job.vendor?.name} · {job.site?.name}, {job.site?.town} · {isRework ? 'No charge' : money(job.value, job.currency)}
        </p>
        <Link to="/briefs/$briefId" params={{ briefId: job.brief_id }} className="link-action text-sm font-medium text-primary">
          View the brief (v{job.brief_version})
        </Link>
      </div>

      {isRework && data.reworkIssue && (
        <div className="card space-y-1 border-primary p-4 text-sm">
          <p className="font-semibold">A visit to put right a problem you reported</p>
          {data.reworkIssue.plan_label && <p>About: {data.reworkIssue.plan_label}</p>}
          <p className="text-ink-2">You said: {data.reworkIssue.description}</p>
          <p className="text-ink-2">There is no charge for this visit. Once the cleaner has finished, check the area: accepting it closes your report and lets the original clean be approved.</p>
        </div>
      )}

      {job.status === 'completed' && !data.canJudge && (
        <p className="card p-4 text-sm text-ink-2">The cleaner has finished. This visit is waiting for the Enterprise's staff or the site manager to check the work.</p>
      )}

      <Section title="What's happened">
        <ol className="space-y-2 border-l-2 border-line pl-4">
          {data.events.map((e) => (
            <li key={e.id} className="text-sm">
              <span className="font-medium">{eventText(e.kind, e.data)}</span>
              <span className="text-ink-2"> · {when(e.at)}</span>
              {e.within_geofence === false && <span className="ml-2 text-alert">away from the site</span>}
            </li>
          ))}
        </ol>
      </Section>

      {['completed', 'quality_verified', 'paid', 'disputed'].includes(job.status) && groups && data.planDay && (
        <Section title={reviewing ? 'Check the work' : 'The work'}>
          <p className="text-sm text-ink-2">
            {reviewing
              ? `This is ${DAY_FULL[data.planDay]}'s work from the schedule you accepted. Look at the photos, then accept each cleaning area or report a problem on the exact one. Money is only released once you approve.`
              : `${DAY_FULL[data.planDay]}'s work from the schedule you accepted.`}
          </p>
          {skipped.length > 0 && (
            <div className="rounded-xl bg-alert-bg p-3 text-sm text-alert" role="note">
              <p className="font-semibold">Skipped by the crew on the day</p>
              <ul className="list-disc pl-5">
                {skipped.map((k) => (
                  <li key={k.name}>
                    {k.name}: {k.reason}
                  </li>
                ))}
              </ul>
            </div>
          )}
          {groups.map((g) => {
            const ids = g.rows.map((r) => r.row.id)
            const open = ids.filter((id) => resultOf(id)?.verdict !== 'met')
            return (
              <div key={g.sub.id} className="card space-y-3 p-4">
                <div className="flex flex-wrap items-baseline justify-between gap-2">
                  <p className="font-semibold">{g.sub.name}</p>
                  <p className="text-xs text-ink-2">{g.section}</p>
                </div>
                <PhotoStrip rows={data.evidence.filter((e) => e.area_id === g.sub.id)} urls={urls} />
                <ul className="divide-y divide-line">
                  {g.rows.map(({ row, method, edit, was }) => {
                    const r = resultOf(row.id)
                    return (
                      <li key={row.id} className="flex flex-wrap items-center justify-between gap-2 py-2 text-sm">
                        <div>
                          <p>
                            {row.name}{' '}
                            <span className="rounded-full bg-tint px-2 py-0.5 text-xs font-semibold text-primary">{row.standard ? 'Your standard' : METHOD_LABEL[method]}</span>
                          </p>
                          {edit && <p className="text-xs text-ink-2">{edit.kind === 'add' ? 'Added by the crew on the day' : `Reworded by the crew on the day (scheduled: ${was})`}</p>}
                          <p className="text-xs text-ink-2">{r?.done ? `Cleaner ticked this ${when(r.done_at)}` : 'Not ticked by the cleaner'}</p>
                        </div>
                        {reviewing && !isRework ? (
                          <span className="flex flex-wrap gap-1">
                            <button className={`btn text-xs ${r?.verdict === 'met' ? 'btn-primary' : 'btn-ghost'}`} onClick={() => void setPlanVerdict([row.id], 'met')}>
                              {r?.verdict === 'not_met' ? 'Accept now' : 'Looks right'}
                            </button>
                            <button className="btn btn-ghost text-xs" onClick={() => setComplaintArea({ id: row.id, label: [g.section, g.sub.name, row.name].join(' > ') })}>
                              Report a problem
                            </button>
                          </span>
                        ) : r?.verdict ? (
                          <Badge value={r.verdict} />
                        ) : null}
                      </li>
                    )
                  })}
                </ul>
                {reviewing && !isRework && open.length > 1 && (
                  <button className="btn btn-ghost w-full text-sm" onClick={() => void setPlanVerdict(open, 'met')}>
                    Everything in {g.sub.name} looks right
                  </button>
                )}
              </div>
            )
          })}
          {reviewing && isRework && (
            <div className="card space-y-3 p-4">
              <ErrorNote message={actionError} />
              <label className="block text-sm">
                A note (optional)
                <textarea className="field mt-1 min-h-[72px] py-2" value={reworkNote} onChange={(e) => setReworkNote(e.target.value)} />
              </label>
              <div className="flex flex-wrap gap-2">
                <button className="btn btn-primary" disabled={busy} onClick={() => void reviewRework(true)}>
                  It is right now: accept
                </button>
                <button className="btn btn-ghost" disabled={busy} onClick={() => void reviewRework(false)}>
                  Still not right
                </button>
              </div>
              <p className="text-xs text-ink-2">If it is still not right, Duly looks at it next.</p>
            </div>
          )}
          {reviewing && !isRework && (
            <div className="card space-y-2 p-4">
              <ErrorNote message={actionError} />
              {planAnyNotMet && <p className="text-sm text-alert">Some areas weren't right. Report a problem on each so the vendor can put it right, then accept it once it is.</p>}
              <button className="btn btn-primary w-full" disabled={busy || !planAllMet} onClick={() => void approve()}>
                {planAllMet ? 'Approve the clean' : 'Check every area to approve'}
              </button>
            </div>
          )}
        </Section>
      )}

      {['completed', 'quality_verified', 'paid', 'disputed'].includes(job.status) && data.mode === 'photos' && (
        <Section title={reviewing ? 'Check the work' : 'The work'}>
          <p className="text-sm text-ink-2">
            The schedule plans nothing for {DAY_FULL[dayOf(new Date(job.scheduled_start))]}, so there is no list of areas to check this time.
            {reviewing ? ' Look at the photos, then approve the visit as a whole or report a problem below. Money is only released once you approve.' : ''}
          </p>
          <div className="card space-y-3 p-4">
            <PhotoStrip rows={data.evidence} urls={urls} />
          </div>
          {reviewing && (
            <div className="card space-y-2 p-4">
              <ErrorNote message={actionError} />
              <button className="btn btn-primary w-full" disabled={busy} onClick={() => void approve()}>
                Approve the visit
              </button>
            </div>
          )}
        </Section>
      )}

      {['completed', 'quality_verified', 'paid', 'disputed'].includes(job.status) && !groups && data.mode !== 'photos' && (
        <Section title={reviewing ? 'Check the work' : 'The work'}>
          {reviewing && (
            <p className="text-sm text-ink-2">Look at the photos and mark each standard. Money is only released once you approve.</p>
          )}
          {data.schedule.map((s) =>
            s.areas.map((a) => (
              <div key={a.id} className="card space-y-3 p-4">
                <p className="font-semibold">
                  {s.name} · {a.name}
                </p>
                <PhotoStrip rows={data.evidence.filter((e) => e.area_id === a.id)} urls={urls} />
                <ul className="space-y-2">
                  {a.standards.map((st) => {
                    const v = verdictOf(a.id, st.id)
                    return (
                      <li key={st.id} className="flex flex-wrap items-center justify-between gap-2 text-sm">
                        <span>{st.text}</span>
                        {reviewing ? (
                          <span className="flex gap-1">
                            <button
                              className={`btn text-xs ${v === 'met' ? 'btn-primary' : 'btn-ghost'}`}
                              onClick={() => void setVerdict(a.id, st.id, 'met')}
                            >
                              Met
                            </button>
                            <button
                              className={`btn text-xs ${v === 'not_met' ? '!bg-alert text-white' : 'btn-ghost'}`}
                              onClick={() => void setVerdict(a.id, st.id, 'not_met')}
                            >
                              Not met
                            </button>
                          </span>
                        ) : v ? (
                          <Badge value={v} />
                        ) : null}
                      </li>
                    )
                  })}
                </ul>
              </div>
            )),
          )}
          {reviewing && (
            <div className="card space-y-2 p-4">
              <ErrorNote message={actionError} />
              {anyNotMet ? (
                <p className="text-sm text-alert">Some standards weren't met. Report it below so the vendor can come back and put it right.</p>
              ) : (
                <button className="btn btn-primary w-full" disabled={busy || !allJudged} onClick={() => void approve()}>
                  {allJudged ? 'Approve the clean' : 'Mark every standard to approve'}
                </button>
              )}
            </div>
          )}
        </Section>
      )}

      {data.workSchedule && (
        <Section title="Work schedule">
          <p className="text-sm text-ink-2">
            What {job.vendor?.name} agreed to do, area by area and day by day. This visit's day is highlighted. If something wasn't done, report it on the exact cleaning area.
          </p>
          <WorkPlanView
            plan={parsePlan(data.workSchedule.plan)}
            legend={parseLegend(data.workSchedule.legend)}
            highlight={data.planDay ?? dayOf(new Date(job.scheduled_start))}
            onReport={!isRework && ['completed', 'quality_verified', 'paid', 'disputed', 'in_progress'].includes(job.status) ? (row, path) => setComplaintArea({ id: row.id, label: path }) : undefined}
          />
        </Section>
      )}

      <Issues jobId={jobId} issues={data.issues} me={data.me} onChange={reload} area={complaintArea} onArea={setComplaintArea} reworks={data.reworks} hideReport={isRework} />

      {data.payments.length > 0 && (
        <Section title="Money">
          <Table head={['What', 'Amount', 'Due', 'Status']}>
            {data.payments.map((p) => (
              <tr key={p.id}>
                <td>{p.note ?? label(p.kind)}</td>
                <td>{money(p.amount, p.currency)}</td>
                <td>{when(p.due_at)}</td>
                <td>
                  <Badge value={p.status} />
                </td>
              </tr>
            ))}
          </Table>
        </Section>
      )}
    </div>
  )
}

function eventText(kind: string, data: unknown): string {
  const d = (data ?? {}) as Record<string, unknown>
  switch (kind) {
    case 'check_in':
      return Number(d.late_minutes) > 0 ? `Cleaner arrived (${String(d.late_minutes)} min late)` : 'Cleaner arrived'
    case 'check_out':
      return 'Cleaner finished'
    case 'status_change':
      return label(String(d.to ?? 'updated'))
    case 'robot_handoff':
      return 'Robot assist'
    default:
      return label(kind)
  }
}

