import { Link, createFileRoute } from '@tanstack/react-router'
import { useEffect, useRef, useState } from 'react'
import { useCrewOutbox } from '#/components/CrewDevice'
import { PhotoStrip, useSignedUrls } from '#/components/Evidence'
import type { EvidenceRow } from '#/components/Evidence'
import { FocusTasks } from '#/components/FocusTasks'
import { DayReport } from '#/components/DayReport'
import { Badge, ErrorNote, Loading } from '#/components/ui'
import { useAuth } from '#/lib/auth'
import { SKIP_CODES, bySection, readOpen, remaining, suggestSkipCode, taskState, writeOpen } from '#/lib/crew/checklist'
import type { SkipCode, TaskState } from '#/lib/crew/checklist'
import { friendlyError } from '#/lib/crew/outbox'
import { shrinkPhoto } from '#/lib/image'
import { must, position, useLoad, when } from '#/lib/format'
import { liveLocation, locationProblem } from '#/lib/location'
import type { LocationFailure } from '#/lib/location'
import { parseSchedule } from '#/lib/schedule'
import type { Area } from '#/lib/schedule'
import { supabase } from '#/lib/supabase'
import { DAY_FULL, METHOD_LABEL, parsePlan, workForDay } from '#/lib/workplan'
import type { Day, VisitEdit } from '#/lib/workplan'

export const Route = createFileRoute('/crew/$jobId')({ component: JobSheet })

function JobSheet() {
  const { jobId } = Route.useParams()
  const { data, error, reload } = useLoad(async () => {
    const db = supabase()
    const job = must(
      await db
        .from('jobs')
        .select(
          'id, status, site_id, vendor_org_id, scheduled_start, scheduled_end, brief_id, brief_version, quote_id, rework_of_issue, site:sites(name, address_line1, town, postcode, access_notes)',
        )
        .eq('id', jobId)
        .single(),
    )
    const [
      version,
      evidence,
      results,
      events,
      workSchedule,
      planDay,
      planResults,
      visitEdits,
      booked,
      checkMode,
      protocols,
    ] = await Promise.all([
      db
        .from('brief_versions')
        .select('schedule, notes, summary')
        .eq('brief_id', job.brief_id)
        .eq('version', job.brief_version)
        .single(),
      db
        .from('evidence')
        .select(
          'id, area_id, kind, storage_path, within_geofence, created_at, file_removed_at',
        )
        .eq('job_id', jobId)
        .order('created_at'),
      db
        .from('area_results')
        .select('area_id, standard_id, done_by_operative, verdict')
        .eq('job_id', jobId),
      db
        .from('job_events')
        .select('kind, at, within_geofence, data')
        .eq('job_id', jobId)
        .eq('kind', 'check_in')
        .order('at'),
      job.quote_id
        ? db
            .from('work_schedules')
            .select('plan, legend')
            .eq('quote_id', job.quote_id)
            .maybeSingle()
        : Promise.resolve({ data: null, error: null }),
      // The visit's weekday when the work schedule decides the check; null means the brief's standards apply.
      db.rpc('job_plan_day', { p_job: jobId }),
      db.from('plan_results').select('plan_item_id, done').eq('job_id', jobId),
      // The crew's changes to today's checklist (skipped, reworded or added areas).
      db.from('visit_area_edits').select('kind, item_id, group_id, name, reason, method, reason_code').eq('job_id', jobId).order('created_at'),
      // A rework visit is for one cleaning area: the booking records which (the crew cannot read the client's report itself).
      job.rework_of_issue
        ? db
            .from('job_events')
            .select('data')
            .eq('job_id', jobId)
            .eq('kind', 'status_change')
            .order('at')
            .limit(1)
        : Promise.resolve({ data: null, error: null }),
      // 'plan': tick the schedule's areas; 'photos': the schedule plans nothing today, so photos only; 'standards': an older job with no schedule.
      db.rpc('job_check_mode', { p_job: jobId }),
      // Approved cleaning protocols for the day's areas; the sheet works without them if this cannot be read.
      db.rpc('job_protocols', { p_job: jobId }),
    ])
    const bookedData = (booked.data?.[0]?.data ?? null) as {
      area?: string
      item?: string
    } | null
    return {
      job,
      schedule: parseSchedule(must(version).schedule),
      notes: must(version).notes,
      summary: must(version).summary,
      evidence: must(evidence) as EvidenceRow[],
      results: must(results),
      checkIn: must(events)[0] ?? null,
      // Not an error if there is none: older jobs have no work schedule.
      plan:
        workSchedule.error || !workSchedule.data
          ? null
          : parsePlan(workSchedule.data.plan),
      planDay: planDay.error
        ? null
        : (planDay.data as string | null as Day | null),
      planResults: planResults.error ? [] : (planResults.data ?? []),
      visitEdits: (visitEdits.error ? [] : (visitEdits.data ?? [])) as VisitEdit[],
      mode: checkMode.error
        ? null
        : (checkMode.data as 'plan' | 'photos' | 'standards' | null),
      protocols: protocols.error ? [] : (protocols.data ?? []),
      rework: job.rework_of_issue
        ? { area: bookedData?.area ?? null, item: bookedData?.item ?? null }
        : null,
    }
  }, [jobId])
  const urls = useSignedUrls(data?.evidence)
  const outbox = useCrewOutbox()
  const waitingPhotos = outbox.entries.filter((e) => e.jobId === jobId).length
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState<string | null>(null)
  const [actionError, setActionError] = useState<string | null>(null)
  const [triedWhileWaiting, setTriedWhileWaiting] = useState(false)
  // Checking in needs where the person is now: see checkIn below.
  const [locating, setLocating] = useState(false)
  const [noLocation, setNoLocation] = useState<LocationFailure | null>(null)
  // Which sections and tasks are open stays across reloads (and a phone that drops the page while the camera is open).
  const [openState, setOpenState] = useState<Record<string, boolean>>(() => readOpen(jobId))
  useEffect(() => writeOpen(jobId, openState), [jobId, openState])
  // A tick shows at once; the refreshed data replaces it.
  const [optimistic, setOptimistic] = useState<Record<string, boolean>>({})
  useEffect(() => setOptimistic({}), [data])
  const [showLeft, setShowLeft] = useState(false)
  // Ending work: the confirmation panel, and the one reason given for whatever is left undone.
  const [ending, setEnding] = useState(false)
  const [endCode, setEndCode] = useState<SkipCode>('next_visit')
  const [endNote, setEndNote] = useState('')

  if (error && !data) {
    return (
      <div className="space-y-3">
        <ErrorNote message={friendlyError(error)} />
        <button className="btn btn-ghost" onClick={reload}>
          Try again
        </button>
      </div>
    )
  }
  if (!data) return <Loading />
  const { job } = data
  const working = job.status === 'in_progress'
  const beforeStart = ['matched', 'en_route', 'on_site', 'requested'].includes(
    job.status,
  )

  // Checking in needs where the person is now. When no live position can be had it says why and lets the person try again, or, if they
  // cannot (indoors, location refused), check in without one: the client then sees that the place was not recorded.
  async function checkIn(withoutLocation = false) {
    setBusy(true)
    setActionError(null)
    setNoLocation(null)
    let pos: { lat: number | null; lng: number | null } = { lat: null, lng: null }
    if (!withoutLocation) {
      setLocating(true)
      const live = await liveLocation()
      setLocating(false)
      if (!live.ok) {
        setBusy(false)
        return setNoLocation(live.reason)
      }
      pos = { lat: live.fix.lat, lng: live.fix.lng }
    }
    const { data: res, error: err } = await supabase()
      .rpc('check_in', {
        p_job: jobId,
        p_lat: pos.lat as number,
        p_lng: pos.lng as number,
      })
      .then(
        (r) => r,
        (e: unknown) => ({ data: null, error: { message: friendlyError(e) } }),
      )
    setBusy(false)
    // Checking in records the time and place as "now", so it is never queued: it needs a real connection.
    if (err) return setActionError(friendlyError(err))
    const r = (res ?? {}) as {
      within_geofence: boolean | null
      late_minutes: number
    }
    setMessage(
      r.within_geofence === false
        ? 'Checked in, but your location looks away from the site. The client will see this.'
        : r.within_geofence === null
          ? 'Checked in without a location, so the client will not see where you were.'
          : 'Checked in on site.',
    )
    reload()
  }

  // Ending work closes the sheet. In a plan, what is still unticked is recorded as skipped with one reason, then the usual
  // finish checks apply (every part that was worked needs its after photo).
  async function complete() {
    setActionError(null)
    if (waitingPhotos > 0) return setTriedWhileWaiting(true)
    setTriedWhileWaiting(false)
    setBusy(true)
    const pos = await position()
    const { data: leftCount, error: err } = groups
      ? await supabase()
          .rpc('end_work', {
            p_job: jobId,
            p_code: endCode,
            p_reason: endNote,
            p_lat: pos.lat as number,
            p_lng: pos.lng as number,
          })
          .then(
            (r) => r,
            (e: unknown) => ({ data: null, error: { message: friendlyError(e) } }),
          )
      : await supabase()
          .rpc('complete_job', {
            p_job: jobId,
            p_lat: pos.lat as number,
            p_lng: pos.lng as number,
          })
          .then(
            (r) => ({ data: 0 as number | null, error: r.error }),
            (e: unknown) => ({ data: null, error: { message: friendlyError(e) } }),
          )
    setBusy(false)
    if (err) return setActionError(friendlyError(err))
    setEnding(false)
    setMessage(
      `Work ended. ${typeof leftCount === 'number' && leftCount > 0 ? `${leftCount} area(s) were left and recorded as skipped. ` : ''}The client has been asked to check the work.`,
    )
    reload()
  }

  const ticked = (area: string, std: string) =>
    data.results.some(
      (r) => r.area_id === area && r.standard_id === std && r.done_by_operative,
    )
  // With a work schedule that plans something for this weekday, the planned cleaning areas are the checklist.
  const groups =
    data.plan && data.planDay
      ? workForDay(data.plan, data.planDay, data.rework?.item, data.visitEdits)
      : null
  const rowDone = (id: string) =>
    optimistic[id] ?? data.planResults.some((r) => r.plan_item_id === id && r.done)
  const hasAfter = (areaId: string) =>
    data.evidence.some((e) => e.area_id === areaId && e.kind === 'photo_after')
  // A schedule that plans nothing today has no areas: the crew take at least one after photo of the work.
  const photosMode = data.mode === 'photos'
  const areas = photosMode
    ? [
        {
          section: 'Photos of the work',
          area: {
            id: 'visit',
            name: 'The visit',
            minutes: 0,
            standards: [] as { id: string; text: string }[],
          },
        },
      ]
    : groups
      ? groups.map((g) => ({
          section: g.section,
          area: {
            id: g.sub.id,
            name: g.sub.name,
            minutes: 0,
            standards: [] as { id: string; text: string }[],
          },
        }))
      : data.schedule.flatMap((s) =>
          s.areas.map((a) => ({ section: s.name, area: a })),
        )
  // A task (a part of the site) is complete only with every area ticked and an after photo.
  const afterCount = (areaId: string) => data.evidence.filter((e) => e.area_id === areaId && e.kind === 'photo_after').length
  const tasks = (groups ?? []).map((g) => {
    const doneRows = g.rows.filter((r) => rowDone(r.row.id)).length
    return { section: g.section, id: g.sub.id, name: g.sub.name, state: taskState(doneRows, g.rows.length, afterCount(g.sub.id)), doneRows, g }
  })
  const blocks = bySection(tasks)
  const left = remaining(tasks)
  // Ticked areas in a task with no after photo: ending work is refused until it has one.
  const blockers = tasks.filter((t) => t.doneRows > 0 && afterCount(t.id) === 0)
  const unfinished = tasks.reduce((n, t) => n + (t.g.rows.length - t.doneRows), 0)
  const setOpen = (key: string, value: boolean) => setOpenState((p) => ({ ...p, [key]: value }))
  function goTo(section: string, id: string) {
    setOpenState((p) => ({ ...p, ['s:' + section]: true, ['t:' + id]: true }))
    setShowLeft(false)
    setTimeout(() => document.getElementById('task-' + id)?.scrollIntoView({ block: 'start', behavior: 'smooth' }), 60)
  }
  const doneAreas = groups
    ? tasks.filter((t) => t.state === 'done').length
    : areas.filter(
        ({ area }) =>
          area.standards.every((st) => ticked(area.id, st.id)) &&
          hasAfter(area.id),
      ).length

  return (
    <div className="space-y-6 pb-44">
      <div>
        <Link
          to="/crew"
          className="link-action text-sm font-medium text-primary"
        >
          ← Your jobs
        </Link>
        <div className="mt-2 flex items-center gap-3">
          <h1 className="text-2xl">{when(job.scheduled_start)}</h1>
          <Badge value={job.status} />
        </div>
        <p className="mt-1 font-medium">{job.site?.name}</p>
        <p className="text-sm text-ink-2">
          {[job.site?.address_line1, job.site?.town, job.site?.postcode]
            .filter(Boolean)
            .join(', ')}
        </p>
        {job.site?.postcode && (
          <a
            href={`https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(job.site.postcode)}`}
            target="_blank"
            rel="noreferrer"
            className="link-action text-sm font-semibold text-primary"
          >
            Directions
          </a>
        )}
        {job.site?.access_notes && (
          <p className="card mt-3 p-3 text-sm">
            Access: {job.site.access_notes}
          </p>
        )}
        {data.summary && (
          <p className="card mt-2 whitespace-pre-line p-3 text-sm">
            What the client expects: {data.summary}
          </p>
        )}
        {data.notes && (
          <p className="card mt-2 p-3 text-sm">Client notes: {data.notes}</p>
        )}
      </div>

      {data.rework && (
        <p className="card border-primary p-3 text-sm">
          <span className="font-semibold">Rework visit:</span> a client reported
          a problem, so you are coming back to put one area right
          {data.rework.area ? `: ${data.rework.area}` : ''}. Tick it, take an
          after photo and finish. There is nothing else to do on this visit.
        </p>
      )}

      {message && (
        <p className="rounded-lg bg-tint p-3 text-sm text-primary">{message}</p>
      )}
      <ErrorNote
        message={
          triedWhileWaiting && waitingPhotos > 0
            ? `${waitingPhotos} photo${waitingPhotos === 1 ? ' is' : 's are'} still waiting to upload. Finish once they have gone, which needs a signal.`
            : (actionError ??
              (error
                ? `We couldn't refresh this job just now, so what you see may be out of date. ${friendlyError(error)}`
                : null))
        }
      />

      {beforeStart && noLocation && (
        <div className="space-y-2 rounded-lg bg-alert-bg p-3 text-sm text-alert" role="alert">
          <p>{locationProblem(noLocation)}</p>
          <button className="btn btn-ghost w-full text-sm" disabled={busy} onClick={() => void checkIn(true)}>
            Check in without my location
          </button>
        </div>
      )}
      {beforeStart && <p className="card p-3 text-sm text-ink-2">Press Start work when you are on site. That opens today's work sheet; End work closes it and sends it to the client.</p>}
      {job.status === 'completed' && !data.rework && <p className="card p-3 text-sm text-ink-2">Work ended. This sheet is closed and the client has been asked to check it.</p>}
      {beforeStart && (
        <button
          className="btn btn-primary w-full"
          disabled={busy}
          onClick={() => void checkIn()}
        >
          {locating ? 'Finding your location…' : busy ? 'Checking in…' : noLocation ? 'Try again' : 'Start work'}
        </button>
      )}

      {photosMode && (
        <p className="card p-3 text-sm text-ink-2">
          The work schedule plans nothing for this day, so there is no
          checklist. Do the work, take at least one after photo, then finish.
        </p>
      )}

      {(working || !beforeStart) && groups && data.planDay && (
        <>
          {working && (
            <p className="text-sm text-ink-2">
              {data.rework
                ? 'Tick the area when it is right, and take an after photo.'
                : `${DAY_FULL[data.planDay]}'s work: tick each cleaning area as you finish it, and take an after photo for every task.`}{' '}
              {doneAreas} of {groups.length} tasks done.
            </p>
          )}
          {blocks.map((b, bi) => {
            const firstOpen = blocks.findIndex((x) => !x.complete) === bi
            const sOpen = openState['s:' + b.section] ?? firstOpen
            return (
              <section key={b.section} className="space-y-2">
                <button
                  type="button"
                  className="card flex min-h-[52px] w-full items-center justify-between gap-3 p-3 text-left"
                  aria-expanded={sOpen}
                  onClick={() => setOpen('s:' + b.section, !sOpen)}
                >
                  <span className="flex min-w-0 items-center gap-3">
                    <Mark state={b.complete ? 'done' : b.tasks.some((t) => t.state === 'needs_photo') ? 'needs_photo' : 'todo'} />
                    <span className="min-w-0">
                      <span className="block truncate font-semibold">{b.section}</span>
                      <span className="block text-xs text-ink-2">
                        {b.done} of {b.tasks.length} tasks done
                      </span>
                    </span>
                  </span>
                  <Chevron open={sOpen} />
                </button>
                {sOpen &&
                  b.tasks.map((t) => (
                    <TaskCard
                      key={t.id}
                      jobId={jobId}
                      groupId={t.id}
                      name={t.name}
                      state={t.state}
                      doneRows={t.doneRows}
                      rows={t.g.rows}
                      editable={working}
                      canEdit={working && !data.rework}
                      done={rowDone}
                      onTick={(id, v) => setOptimistic((p) => ({ ...p, [id]: v }))}
                      protocols={data.protocols.filter((x) => t.g.rows.some((r) => r.row.id === x.item_id))}
                      evidence={data.evidence.filter((e) => e.area_id === t.id)}
                      urls={urls}
                      onChange={reload}
                      open={openState['t:' + t.id] ?? false}
                      setOpen={(v) => setOpen('t:' + t.id, v)}
                    />
                  ))}
              </section>
            )
          })}
        </>
      )}

      {(working || !beforeStart) && !groups && (
        <>
          {working && (
            <p className="text-sm text-ink-2">
              {photosMode
                ? 'Take at least one after photo of the work.'
                : `For each area: tick every standard and take an after photo. ${doneAreas} of ${areas.length} areas done.`}
            </p>
          )}
          {areas.map(({ section, area }) => (
            <AreaCard
              key={area.id}
              jobId={jobId}
              section={section}
              area={area}
              editable={working}
              ticked={(std) => ticked(area.id, std)}
              evidence={data.evidence.filter((e) => e.area_id === area.id)}
              urls={urls}
              onChange={reload}
            />
          ))}
        </>
      )}

      {!data.rework && (working || !beforeStart) && (
        <section className="space-y-2" aria-label="Focus tasks">
          <FocusTasks
            mode="crew"
            scope={{ siteId: job.site_id, vendorId: job.vendor_org_id }}
            jobId={jobId}
            onSite={working}
          />
        </section>
      )}

      {(working || job.status === 'completed') && (
        <DayReport jobId={jobId} refreshKey={`${data.planResults.length}-${data.evidence.length}-${data.visitEdits.length}-${job.status}`} />
      )}

      {working && (
        <div className="fixed inset-x-0 bottom-0 border-t border-line bg-ground px-3 pt-3 pb-[max(0.75rem,env(safe-area-inset-bottom))]">
          <div className="mx-auto max-w-xl space-y-2">
            {showLeft && !ending && left.length > 0 && (
              <ul className="card max-h-64 divide-y divide-line overflow-y-auto overscroll-contain">
                {left.map(({ task, needs }) => (
                  <li key={task.id}>
                    <button type="button" className="flex min-h-[52px] w-full items-center justify-between gap-3 p-3 text-left" onClick={() => goTo(task.section, task.id)}>
                      <span className="min-w-0">
                        <span className="block truncate font-semibold">{task.name}</span>
                        <span className="block truncate text-xs text-ink-2">
                          {task.section} · {needs}
                        </span>
                      </span>
                      <span className="shrink-0 text-sm font-semibold text-primary">Go</span>
                    </button>
                  </li>
                ))}
              </ul>
            )}
            {!ending && doneAreas < areas.length && groups && left.length > 0 && (
              <button type="button" className="btn btn-ghost w-full text-sm" onClick={() => setShowLeft((v) => !v)}>
                {showLeft ? 'Hide the list' : 'Show me what is left'}
              </button>
            )}
            {ending ? (
              <div className="card max-h-[65vh] space-y-2 overflow-y-auto overscroll-contain p-3">
                <p className="font-semibold">End work and close the sheet?</p>
                {!groups && doneAreas < areas.length ? (
                  <p className="text-sm text-alert">{areas.length - doneAreas} area(s) still need ticking and an after photo before you can end work.</p>
                ) : (
                  <>
                    {blockers.length > 0 && (
                      <div className="rounded-lg bg-alert-bg p-2 text-sm text-alert" role="status">
                        <p>No after photo yet for:</p>
                        <ul className="list-disc pl-5">
                          {blockers.map((t) => (
                            <li key={t.id}>
                              {t.name}{' '}
                              <button type="button" className="font-semibold underline" onClick={() => { setEnding(false); goTo(t.section, t.id) }}>
                                Take one
                              </button>
                            </li>
                          ))}
                        </ul>
                        <p>You can still end work. These tasks will be recorded as ticked without a photo, not as complete.</p>
                      </div>
                    )}
                    {groups && unfinished > 0 && (
                      <div className="space-y-1">
                        <p className="text-sm">
                          {unfinished} area(s) in {left.length} task(s) are not ticked. They will be recorded as skipped. Why?
                        </p>
                        <div className="grid grid-cols-1 gap-1">
                          {SKIP_CODES.map((c) => (
                            <label key={c.code} className="flex min-h-[44px] cursor-pointer items-center gap-3 text-sm">
                              <input type="radio" name="end-why" className="size-5 accent-[var(--color-primary)]" checked={endCode === c.code} onChange={() => setEndCode(c.code)} />
                              {c.label}
                            </label>
                          ))}
                        </div>
                        <input
                          className="field text-base"
                          value={endNote}
                          maxLength={300}
                          placeholder={endCode === 'other' ? 'Say what happened' : 'Anything the supervisor should know (optional)'}
                          aria-label="Note about what was left"
                          onChange={(e) => setEndNote(e.target.value)}
                        />
                      </div>
                    )}
                    {groups && unfinished === 0 && blockers.length === 0 && <p className="text-sm text-ink-2">Every area is ticked and photographed. This sends the work to the client.</p>}
                  </>
                )}
                <div className="flex gap-2">
                  <button
                    className="btn btn-primary flex-1"
                    disabled={busy || (!groups && doneAreas < areas.length) || (endCode === 'other' && unfinished > 0 && !endNote.trim())}
                    onClick={() => void complete()}
                  >
                    {busy ? 'Ending…' : 'End work'}
                  </button>
                  <button className="btn btn-ghost" disabled={busy} onClick={() => setEnding(false)}>
                    Not yet
                  </button>
                </div>
              </div>
            ) : (
              <button className="btn btn-primary w-full" disabled={busy} onClick={() => setEnding(true)}>
                {left.length > 0 || (!groups && doneAreas < areas.length) ? `End work (${groups ? left.length : areas.length - doneAreas} ${groups ? 'task(s)' : 'area(s)'} not finished)` : 'End work'}
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  )
}

/** Taking and sending photos for one area or sub-section: sent now if there is a signal, otherwise kept on the phone. */
function usePhotos(jobId: string, areaId: string, onChange: () => void) {
  const { session } = useAuth()
  const outbox = useCrewOutbox()
  const saved = outbox.entries.filter(
    (e) => e.jobId === jobId && e.areaId === areaId,
  )
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [note, setNote] = useState<string | null>(null)

  async function upload(
    file: File | undefined,
    kind: 'photo_before' | 'photo_after',
    planItemId?: string,
  ) {
    if (!file) return
    const userId = session?.user.id
    if (!userId) return setError('Please sign in again.')
    setBusy(true)
    setError(null)
    setNote(null)
    try {
      // Where and when the photo was taken is fixed now, so a late upload still records the real time and place.
      const pos = await position()
      // Camera files are 3 to 6 MB: shrink to a clear 1600 px JPEG before it is kept or sent.
      const photo = await shrinkPhoto(file)
      const mime = photo.type || file.type || 'image/jpeg'
      const ext = mime === 'image/png' ? 'png' : mime === 'image/webp' ? 'webp' : mime === 'image/heic' ? 'heic' : 'jpg'
      const outcome = await outbox.submit({
        id: crypto.randomUUID(),
        userId,
        jobId,
        areaId,
        planItemId: planItemId ?? null,
        kind,
        path: `${jobId}/${areaId}/${Date.now()}-${kind}.${ext}`,
        mime,
        blob: photo,
        lat: pos.lat,
        lng: pos.lng,
        takenAt: new Date().toISOString(),
      })
      if (outcome === 'sent') onChange()
      else
        setNote(
          'Saved on this phone. It will upload as soon as you have a signal.',
        )
    } catch (err) {
      setError(friendlyError(err))
    }
    setBusy(false)
  }

  return { busy, error, setError, note, setNote, saved, upload }
}

function SavedNotice({ saved }: { saved: { status: string }[] }) {
  if (saved.length === 0) return null
  const waiting = saved.filter((e) => e.status === 'waiting').length
  return (
    <p className="rounded-lg bg-line/50 p-2 text-xs text-ink-2">
      {waiting > 0 &&
        `${waiting} photo${waiting === 1 ? '' : 's'} saved on this phone, waiting to upload. `}
      {saved.some((e) => e.status === 'failed') &&
        'One could not be sent: see the notice at the top.'}
    </p>
  )
}

function AreaCard({
  jobId,
  section,
  area,
  editable,
  ticked,
  evidence,
  urls,
  onChange,
}: {
  jobId: string
  section: string
  area: Area
  editable: boolean
  ticked: (std: string) => boolean
  evidence: EvidenceRow[]
  urls: Record<string, string>
  onChange: () => void
}) {
  const photos = usePhotos(jobId, area.id, onChange)
  const { busy, error, setError, note, setNote, saved, upload } = photos
  const before = useRef<HTMLInputElement>(null)
  const after = useRef<HTMLInputElement>(null)

  async function toggle(std: string) {
    setError(null)
    const db = supabase()
    const { error: err } = ticked(std)
      ? await db
          .from('area_results')
          .update({ done_by_operative: false })
          .eq('job_id', jobId)
          .eq('area_id', area.id)
          .eq('standard_id', std)
      : await db
          .from('area_results')
          .upsert(
            {
              job_id: jobId,
              area_id: area.id,
              standard_id: std,
              done_by_operative: true,
            },
            { onConflict: 'job_id,area_id,standard_id' },
          )
    if (err) return setError(friendlyError(err))
    onChange()
  }

  async function robotAssist() {
    const { data: user } = await supabase().auth.getUser()
    const { error: err } = await supabase()
      .from('job_events')
      .insert({
        job_id: jobId,
        kind: 'robot_handoff',
        actor: user.user?.id,
        data: { area_id: area.id, area: area.name },
      })
    if (err) return setError(friendlyError(err))
    setNote('Robot assist logged for this area.')
  }

  return (
    <div className="card space-y-3 p-4">
      <div className="flex items-baseline justify-between gap-2">
        <p className="font-semibold">{area.name}</p>
        <p className="text-xs text-ink-2">
          {section}
          {area.minutes > 0 ? ` · ${area.minutes} min` : ''}
        </p>
      </div>
      <ul className="space-y-1">
        {area.standards.map((st) => (
          <li key={st.id}>
            <label
              className={`flex min-h-[44px] items-center gap-3 ${editable ? 'cursor-pointer' : ''}`}
            >
              <input
                type="checkbox"
                className="size-5 accent-[var(--color-primary)]"
                checked={ticked(st.id)}
                disabled={!editable}
                onChange={() => void toggle(st.id)}
              />
              <span className="text-sm">{st.text}</span>
            </label>
          </li>
        ))}
      </ul>
      <PhotoStrip rows={evidence} urls={urls} />
      {editable && (
        <div className="flex flex-wrap gap-2">
          <input
            ref={before}
            type="file"
            accept="image/*"
            capture="environment"
            className="hidden"
            onChange={(e) => void upload(e.target.files?.[0], 'photo_before')}
          />
          <input
            ref={after}
            type="file"
            accept="image/*"
            capture="environment"
            className="hidden"
            onChange={(e) => void upload(e.target.files?.[0], 'photo_after')}
          />
          <button
            className="btn btn-ghost text-sm"
            disabled={busy}
            onClick={() => before.current?.click()}
          >
            Before photo
          </button>
          <button
            className="btn btn-primary text-sm"
            disabled={busy}
            onClick={() => after.current?.click()}
          >
            {busy ? 'Uploading…' : 'After photo'}
          </button>
          <button
            className="btn btn-ghost text-sm"
            onClick={() => void robotAssist()}
          >
            Robot assist
          </button>
        </div>
      )}
      <SavedNotice saved={saved} />
      {note && <p className="text-xs text-primary">{note}</p>}
      <ErrorNote message={error} />
    </div>
  )
}

function Mark({ state }: { state: TaskState }) {
  const base = 'flex size-7 shrink-0 items-center justify-center rounded-full text-sm font-bold'
  if (state === 'done') return <span className={`${base} bg-primary text-white`} aria-label="Done">✓</span>
  if (state === 'needs_photo') return <span className={`${base} bg-alert-bg text-alert`} aria-label="Needs an after photo">!</span>
  if (state === 'in_progress') return <span className={`${base} bg-tint text-primary`} aria-label="Started">…</span>
  return <span className={`${base} border border-line`} aria-label="Not started" />
}

function Chevron({ open }: { open: boolean }) {
  return (
    <span aria-hidden className={`shrink-0 text-ink-2 transition-transform ${open ? 'rotate-180' : ''}`}>
      ▾
    </span>
  )
}

/**
 * One task: a part of the site with its cleaning areas. Closed it is one line with a mark; a finished task (every area ticked and an
 * after photo) closes itself and stays closed unless the person opens it to correct something.
 */
function TaskCard({
  jobId,
  groupId,
  name,
  state,
  doneRows,
  rows,
  editable,
  canEdit,
  done,
  onTick,
  protocols,
  evidence,
  urls,
  onChange,
  open,
  setOpen,
}: {
  jobId: string
  groupId: string
  name: string
  state: TaskState
  doneRows: number
  rows: {
    row: { id: string; name: string; standard?: boolean }
    method: keyof typeof METHOD_LABEL
    edit?: VisitEdit
    was?: string
    wasMethod?: keyof typeof METHOD_LABEL
  }[]
  editable: boolean
  canEdit: boolean
  done: (id: string) => boolean
  onTick: (id: string, value: boolean) => void
  protocols: { protocol_id: string; title: string; surface: string | null; contamination: string | null; steps: string; dilution: string | null; contact_minutes: number | null; ppe: string | null; precautions: string | null }[]
  evidence: EvidenceRow[]
  urls: Record<string, string>
  onChange: () => void
  open: boolean
  setOpen: (v: boolean) => void
}) {
  const { busy, error, setError, note, saved, upload } = usePhotos(jobId, groupId, onChange)
  const before = useRef<HTMLInputElement>(null)
  const after = useRef<HTMLInputElement>(null)
  const rowShot = useRef<HTMLInputElement>(null)
  const [rowFor, setRowFor] = useState<string | null>(null)
  // One open editor at a time: more options for an area, reword, skip, or add.
  const [editing, setEditing] = useState<{ id: string; mode: 'more' | 'reword' | 'skip' | 'add' } | null>(null)
  const [text, setText] = useState('')
  const [code, setCode] = useState<SkipCode | null>(null)

  // A task that has just been completed folds away.
  const was = useRef(state)
  useEffect(() => {
    if (was.current !== 'done' && state === 'done') setOpen(false)
    was.current = state
  }, [state, setOpen])

  function close() {
    setEditing(null)
    setText('')
    setCode(null)
  }

  async function change(args: { kind: string; item?: string; name?: string; reason?: string; group?: string; method?: string; code?: string }) {
    setError(null)
    const { error: err } = await supabase().rpc('edit_visit_area', {
      p_job: jobId,
      p_kind: args.kind,
      p_item: args.item,
      p_name: args.name,
      p_reason: args.reason,
      p_group: args.group,
      p_method: args.method,
      p_code: args.code,
    })
    if (err) return setError(friendlyError(err))
    close()
    onChange()
  }

  async function toggle(id: string) {
    setError(null)
    const db = supabase()
    const next = !done(id)
    onTick(id, next)
    const { error: err } = next
      ? await db.from('plan_results').upsert({ job_id: jobId, plan_item_id: id, done: true }, { onConflict: 'job_id,plan_item_id' })
      : await db.from('plan_results').update({ done: false }).eq('job_id', jobId).eq('plan_item_id', id)
    if (err) {
      onTick(id, !next)
      return setError(friendlyError(err))
    }
    onChange()
  }

  // Ticking a whole task in one go (the crew did every area here). The photo is still needed before the task counts as complete.
  async function tickAll() {
    setError(null)
    const todo = rows.filter(({ row }) => !done(row.id)).map(({ row }) => row.id)
    if (todo.length === 0) return
    todo.forEach((id) => onTick(id, true))
    const { error: err } = await supabase()
      .from('plan_results')
      .upsert(todo.map((id) => ({ job_id: jobId, plan_item_id: id, done: true })), { onConflict: 'job_id,plan_item_id' })
    if (err) {
      todo.forEach((id) => onTick(id, false))
      return setError(friendlyError(err))
    }
    onChange()
  }

  const stateText =
    state === 'done'
      ? 'Done'
      : state === 'needs_photo'
        ? 'Needs an after photo'
        : `${doneRows} of ${rows.length} areas ticked`

  return (
    <div id={`task-${groupId}`} className="card scroll-mt-24 overflow-hidden">
      <button type="button" className="flex min-h-[56px] w-full items-center justify-between gap-3 p-3 text-left" aria-expanded={open} onClick={() => setOpen(!open)}>
        <span className="flex min-w-0 items-center gap-3">
          <Mark state={state} />
          <span className="min-w-0">
            <span className="block truncate font-semibold">{name}</span>
            <span className={`block text-xs ${state === 'needs_photo' ? 'font-semibold text-alert' : 'text-ink-2'}`}>{stateText}</span>
          </span>
        </span>
        <span className="flex shrink-0 items-center gap-2">
          {state === 'done' && !open && <span className="text-xs text-ink-2">Correct</span>}
          <Chevron open={open} />
        </span>
      </button>

      {open && (
        <div className="space-y-3 border-t border-line p-3">
          {state === 'done' && <p className="rounded-lg bg-tint p-2 text-xs text-primary">Completed. Change something only if a correction is needed.</p>}
          {state === 'needs_photo' && (
            <p className="rounded-lg bg-alert-bg p-2 text-sm text-alert" role="status">
              Every area is ticked. This task is not complete until you take an after photo.
            </p>
          )}
          {protocols.length > 0 && (
            <div className="space-y-2">
              {[...new Map(protocols.map((x) => [x.protocol_id, x])).values()].map((x) => (
                <details key={x.protocol_id} className="rounded-lg border border-line bg-tint/40 p-2 text-sm">
                  <summary className="min-h-[44px] cursor-pointer py-2 font-medium">How to clean this: {x.title}</summary>
                  <div className="space-y-1 pb-1 text-ink-2">
                    {(x.surface || x.contamination) && <p>{[x.surface, x.contamination].filter(Boolean).join(' · ')}</p>}
                    <p className="whitespace-pre-line text-ink">{x.steps}</p>
                    {x.dilution && <p>Product and dilution: {x.dilution}</p>}
                    {x.contact_minutes != null && <p>Contact time: {x.contact_minutes} minutes</p>}
                    {x.ppe && <p>Wear: {x.ppe}</p>}
                    {x.precautions && <p className="text-alert">Take care: {x.precautions}</p>}
                    <p className="text-xs">Approved by your vendor administrator.</p>
                  </div>
                </details>
              ))}
            </div>
          )}
          {editable && doneRows < rows.length && (
            <button type="button" className="btn btn-ghost w-full text-sm" disabled={busy} onClick={() => void tickAll()}>
              Tick every area in this task
            </button>
          )}
          <ul className="space-y-2">
            {rows.map(({ row, method, edit, was: wasName, wasMethod }) => (
              <li key={row.id} className="space-y-1 border-b border-line pb-2 last:border-0 last:pb-0">
                <label className={`flex min-h-[44px] items-start gap-3 py-2 ${editable ? 'cursor-pointer' : ''}`}>
                  <input
                    type="checkbox"
                    className="mt-0.5 size-7 shrink-0 accent-[var(--color-primary)]"
                    checked={done(row.id)}
                    disabled={!editable}
                    onChange={() => void toggle(row.id)}
                  />
                  <span className="min-w-0 flex-1 text-base leading-snug">{row.name}</span>
                </label>
                <div className="flex flex-wrap items-center gap-2 pl-10">
                  {canEdit && !row.standard ? (
                    <div className="w-36">
                      <select
                        className="field text-base"
                        aria-label={`How ${row.name} is cleaned today`}
                        value={method}
                        onChange={(e) => void change({ kind: 'method', item: row.id, method: e.target.value })}
                      >
                        {Object.entries(METHOD_LABEL).map(([m, label]) => (
                          <option key={m} value={m}>
                            {label}
                          </option>
                        ))}
                      </select>
                    </div>
                  ) : (
                    <span className="rounded-full bg-tint px-2 py-0.5 text-xs font-semibold text-primary">{row.standard ? 'Client standard' : METHOD_LABEL[method]}</span>
                  )}
                  {editable && (
                    <button
                      className="btn btn-ghost text-sm"
                      disabled={busy}
                      aria-label={`Photo of ${row.name}`}
                      onClick={() => {
                        setRowFor(row.id)
                        rowShot.current?.click()
                      }}
                    >
                      Photo
                    </button>
                  )}
                  {canEdit && (
                    <button
                      className="btn btn-ghost text-sm"
                      aria-label={`More for ${row.name}`}
                      aria-expanded={editing?.id === row.id}
                      onClick={() => (editing?.id === row.id ? close() : setEditing({ id: row.id, mode: 'more' }))}
                    >
                      More
                    </button>
                  )}
                </div>
                {edit && (
                  <p className="text-xs text-ink-2">
                    {edit.kind === 'add' ? 'Added today' : wasName ? `Reworded today (scheduled: ${wasName})` : ''}
                    {wasMethod ? `${wasName || edit.kind === 'add' ? ' · ' : ''}Method changed today (scheduled: ${METHOD_LABEL[wasMethod]})` : ''}
                  </p>
                )}
                {canEdit && editing?.id === row.id && editing.mode === 'more' && (
                  <div className="flex flex-wrap gap-2">
                    <button
                      className="btn btn-ghost text-xs"
                      onClick={() => {
                        setEditing({ id: row.id, mode: 'reword' })
                        setText(row.name)
                      }}
                    >
                      Reword
                    </button>
                    {edit?.kind === 'add' ? (
                      <button className="btn btn-ghost text-xs" disabled={busy} onClick={() => void change({ kind: 'undo', item: row.id })}>
                        Remove
                      </button>
                    ) : (
                      <>
                        {edit && (
                          <button className="btn btn-ghost text-xs" disabled={busy} onClick={() => void change({ kind: 'undo', item: row.id })}>
                            Put back as scheduled
                          </button>
                        )}
                        <button
                          className="btn btn-ghost text-xs"
                          onClick={() => {
                            setEditing({ id: row.id, mode: 'skip' })
                            setText('')
                            setCode(null)
                          }}
                        >
                          Skip today
                        </button>
                      </>
                    )}
                  </div>
                )}
                {canEdit && editing?.id === row.id && editing.mode === 'reword' && (
                  <form
                    className="flex flex-wrap gap-2"
                    onSubmit={(e) => {
                      e.preventDefault()
                      void change({ kind: 'rename', item: row.id, name: text })
                    }}
                  >
                    <input className="field min-w-0 flex-1 text-base" value={text} maxLength={120} aria-label="New wording" onChange={(e) => setText(e.target.value)} />
                    <button className="btn btn-primary text-sm" disabled={!text.trim()}>
                      Save
                    </button>
                    <button type="button" className="btn btn-ghost text-sm" onClick={close}>
                      Cancel
                    </button>
                  </form>
                )}
                {canEdit && editing?.id === row.id && editing.mode === 'skip' && (
                  <form
                    className="space-y-2 rounded-lg bg-line/40 p-2"
                    onSubmit={(e) => {
                      e.preventDefault()
                      if (code) void change({ kind: 'skip', item: row.id, code, reason: text })
                    }}
                  >
                    <p className="text-sm font-semibold">Why is it being skipped?</p>
                    <div className="grid grid-cols-1 gap-1">
                      {SKIP_CODES.map((c) => (
                        <label key={c.code} className="flex min-h-[44px] cursor-pointer items-center gap-3 text-sm">
                          <input type="radio" name={`why-${row.id}`} className="size-5 accent-[var(--color-primary)]" checked={code === c.code} onChange={() => setCode(c.code)} />
                          {c.label}
                        </label>
                      ))}
                    </div>
                    <input
                      className="field text-base"
                      value={text}
                      maxLength={300}
                      placeholder={code === 'other' ? 'Say what happened' : 'Anything the supervisor should know (optional)'}
                      aria-label="Note about the skip"
                      onChange={(e) => {
                        setText(e.target.value)
                        // A reason read from the words: pre-selected, and the person can change it.
                        if (!code) setCode(suggestSkipCode(e.target.value))
                      }}
                    />
                    <div className="flex gap-2">
                      <button className="btn btn-primary text-sm" disabled={!code || (code === 'other' && !text.trim()) || busy}>
                        Skip
                      </button>
                      <button type="button" className="btn btn-ghost text-sm" onClick={close}>
                        Cancel
                      </button>
                    </div>
                  </form>
                )}
              </li>
            ))}
          </ul>

          {canEdit &&
            (editing?.id === groupId && editing.mode === 'add' ? (
              <form
                className="flex flex-wrap gap-2"
                onSubmit={(e) => {
                  e.preventDefault()
                  void change({ kind: 'add', name: text, group: groupId })
                }}
              >
                <input className="field min-w-0 flex-1 text-base" value={text} maxLength={120} placeholder="What else needs doing here?" aria-label="Area to add" onChange={(e) => setText(e.target.value)} />
                <button className="btn btn-primary text-sm" disabled={!text.trim()}>
                  Add
                </button>
                <button type="button" className="btn btn-ghost text-sm" onClick={close}>
                  Cancel
                </button>
              </form>
            ) : (
              <button
                className="btn btn-ghost text-sm"
                onClick={() => {
                  setEditing({ id: groupId, mode: 'add' })
                  setText('')
                }}
              >
                Add an area
              </button>
            ))}

          <PhotoStrip rows={evidence} urls={urls} />
          {editable && (
            <div className="flex flex-wrap gap-2">
              <input ref={before} type="file" accept="image/*" capture="environment" className="hidden" onChange={(e) => void upload(e.target.files?.[0], 'photo_before')} />
              <input ref={after} type="file" accept="image/*" capture="environment" className="hidden" onChange={(e) => void upload(e.target.files?.[0], 'photo_after')} />
              <input
                ref={rowShot}
                type="file"
                accept="image/*"
                capture="environment"
                className="hidden"
                onChange={(e) => {
                  const f = e.target.files?.[0]
                  const id = rowFor ?? undefined
                  e.target.value = ''
                  void upload(f, 'photo_after', id)
                }}
              />
              <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => before.current?.click()}>
                Before photo
              </button>
              <button className="btn btn-primary text-sm" disabled={busy} onClick={() => after.current?.click()}>
                {busy ? 'Uploading…' : 'After photo'}
              </button>
            </div>
          )}
          <SavedNotice saved={saved} />
          {note && <p className="text-xs text-primary">{note}</p>}
          <ErrorNote message={error} />
        </div>
      )}
    </div>
  )
}
