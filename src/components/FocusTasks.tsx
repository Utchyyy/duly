import { useEffect, useRef, useState } from 'react'
import { Empty } from '#/components/Shells'
import { useCrewOutbox } from '#/components/CrewDevice'
import { Badge, ErrorNote, Field, Loading } from '#/components/ui'
import { useAuth } from '#/lib/auth'
import { friendlyError } from '#/lib/crew/outbox'
import { must, useLoad, when } from '#/lib/format'
import { SIDE_LABEL, checkFocusPhoto, finishProblem, focusPhotoPath, isOverdue } from '#/lib/focus'
import type { FocusPhotoKind, FocusSide } from '#/lib/focus'
import { shrinkPhoto } from '#/lib/image'
import { supabase } from '#/lib/supabase'

/**
 * Focus tasks: one-off jobs outside the routine work schedule, done with a before and an after photo.
 * `crew` lists the open tasks for one site and vendor (on a job sheet); `vendor` and `enterprise` list and raise tasks across sites.
 * A cleaner who is on site (`onSite`: checked in to a visit) can also add a task and reword or remove the vendor's own, using their discretion
 * when something comes up; a task the Enterprise raised stays the Enterprise's to change.
 * The database decides who may do what; the buttons shown here only follow it.
 */
export type FocusScope = { siteId?: string; vendorId?: string }

type Pair = { site_id: string; vendor_org_id: string; site: string; vendor: string }

export function FocusTasks({ mode, scope = {}, jobId, onSite = false }: { mode: 'crew' | 'vendor' | 'enterprise'; scope?: FocusScope; jobId?: string; onSite?: boolean }) {
  const { data, error, reload } = useLoad(async () => {
    const db = supabase()
    let q = db
      .from('focus_tasks')
      .select('id, site_id, vendor_org_id, area_name, body, urgency, due_by, status, raised_by_side, created_at, pre_path, post_path, done_at, site:sites(name), vendor:organisations!focus_tasks_vendor_org_id_fkey(name)')
      .order('urgency', { ascending: false })
      .order('created_at', { ascending: false })
    if (scope.siteId) q = q.eq('site_id', scope.siteId)
    if (scope.vendorId) q = q.eq('vendor_org_id', scope.vendorId)
    const tasks = must(await q)
    const pairs: Pair[] =
      mode === 'crew'
        ? []
        : must(await db.from('jobs').select('site_id, vendor_org_id, site:sites(name), vendor:organisations!jobs_vendor_org_id_fkey(name)').neq('status', 'cancelled').limit(500)).reduce<Pair[]>((out, j) => {
            if (!out.some((p) => p.site_id === j.site_id && p.vendor_org_id === j.vendor_org_id) && (!scope.vendorId || j.vendor_org_id === scope.vendorId))
              out.push({ site_id: j.site_id, vendor_org_id: j.vendor_org_id, site: j.site?.name ?? 'Site', vendor: j.vendor?.name ?? 'Vendor' })
            return out
          }, [])
    return { tasks, pairs }
  }, [scope.siteId, scope.vendorId, mode])
  const urls = usePhotoUrls(data?.tasks)
  // When a photo that was waiting on the phone has gone, look again so it shows.
  const waitingNow = useOptionalOutbox(mode)?.entries.length ?? 0
  const waitingBefore = useRef(waitingNow)
  useEffect(() => {
    if (waitingNow < waitingBefore.current) reload()
    waitingBefore.current = waitingNow
  }, [waitingNow])
  if (error && !data) return <ErrorNote message={error} />
  if (!data) return <Loading />
  const open = data.tasks.filter((t) => t.status === 'open')
  const closed = data.tasks.filter((t) => t.status !== 'open')
  return (
    <div className="space-y-4">
      {mode !== 'crew' && <RaiseForm pairs={data.pairs} onRaised={reload} />}
      {mode === 'crew' && onSite && scope.siteId && scope.vendorId && (
        <RaiseForm
          title="Add a task"
          pairs={[{ site_id: scope.siteId, vendor_org_id: scope.vendorId, site: '', vendor: '' }]}
          onRaised={reload}
        />
      )}
      {open.length === 0 ? (
        mode === 'crew' ? null : <Empty title="No open focus tasks">Anything raised outside the routine schedule appears here until it is done.</Empty>
      ) : (
        <div className="space-y-3">
          {mode === 'crew' && <h2 className="text-lg">Focus tasks for this site</h2>}
          {open.map((t) => (
            <TaskCard key={t.id} task={t} urls={urls} mode={mode} jobId={jobId} onChange={reload} />
          ))}
        </div>
      )}
      {mode !== 'crew' && closed.length > 0 && (
        <details className="card p-4">
          <summary className="flex min-h-[44px] cursor-pointer items-center font-semibold">Done and cancelled ({closed.length})</summary>
          <div className="mt-3 space-y-3">
            {closed.map((t) => (
              <TaskCard key={t.id} task={t} urls={urls} mode={mode} onChange={reload} />
            ))}
          </div>
        </details>
      )}
    </div>
  )
}

type TaskRow = {
  id: string
  site_id: string
  vendor_org_id: string
  area_name: string | null
  body: string
  urgency: string
  due_by: string | null
  status: string
  raised_by_side: string
  created_at: string
  pre_path: string | null
  post_path: string | null
  done_at: string | null
  site: { name: string } | null
  vendor: { name: string } | null
}

/** Signed links for the before and after photos (the bucket is private). */
function usePhotoUrls(tasks: { pre_path: string | null; post_path: string | null }[] | undefined): Record<string, string> {
  const [urls, setUrls] = useState<Record<string, string>>({})
  const paths = (tasks ?? []).flatMap((t) => [t.pre_path, t.post_path]).filter((p): p is string => !!p)
  const key = paths.join('|')
  useEffect(() => {
    if (paths.length === 0) return
    void supabase()
      .storage.from('focus-evidence')
      .createSignedUrls(paths, 3600)
      .then(({ data }) => {
        const out: Record<string, string> = {}
        for (const d of data ?? []) if (d.path && d.signedUrl) out[d.path] = d.signedUrl
        setUrls(out)
      })
  }, [key])
  return urls
}

function RaiseForm({ pairs, onRaised, title = 'Raise a focus task' }: { pairs: Pair[]; onRaised: () => void; title?: string }) {
  const [pair, setPair] = useState(0)
  const [body, setBody] = useState('')
  const [area, setArea] = useState('')
  const [today, setToday] = useState(false)
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  if (pairs.length === 0) return <p className="card p-4 text-sm text-ink-2">Focus tasks can be raised once a vendor has a visit booked at a site.</p>
  const chosen = pairs[Math.min(pair, pairs.length - 1)]!
  async function raise() {
    if (!body.trim()) return setProblem('Say what needs doing.')
    setBusy(true)
    setProblem(null)
    const { error } = await supabase().rpc('raise_focus_task', {
      p_site: chosen.site_id,
      p_vendor: chosen.vendor_org_id,
      p_body: body.trim(),
      p_area: area.trim() || undefined,
      p_urgency: today ? 'today' : 'normal',
    })
    setBusy(false)
    if (error) return setProblem(error.message)
    setBody('')
    setArea('')
    setToday(false)
    onRaised()
  }
  return (
    <div className="card space-y-3 p-4">
      <h2 className="text-lg">{title}</h2>
      {pairs.length > 1 && (
        <Field label="Site and vendor" htmlFor="focus-pair">
          <select id="focus-pair" className="field" value={pair} onChange={(e) => setPair(Number(e.target.value))}>
            {pairs.map((p, i) => (
              <option key={`${p.site_id}-${p.vendor_org_id}`} value={i}>
                {p.site} · {p.vendor}
              </option>
            ))}
          </select>
        </Field>
      )}
      <Field label="What needs doing" htmlFor="focus-body">
        <input id="focus-body" className="field" maxLength={300} value={body} onChange={(e) => setBody(e.target.value)} placeholder="e.g. Descale the shower heads" />
      </Field>
      <Field label="Where (optional)" htmlFor="focus-area">
        <input id="focus-area" className="field" maxLength={100} value={area} onChange={(e) => setArea(e.target.value)} placeholder="e.g. Ladies changing room" />
      </Field>
      <label className="flex min-h-[44px] items-center gap-2 text-sm">
        <input type="checkbox" className="size-5" checked={today} onChange={(e) => setToday(e.target.checked)} /> Needs doing today
      </label>
      <ErrorNote message={problem} />
      <button className="btn btn-primary" disabled={busy} onClick={() => void raise()}>
        {busy ? 'Saving…' : title === 'Add a task' ? 'Add task' : 'Raise task'}
      </button>
    </div>
  )
}

function TaskCard({ task, urls, mode, jobId, onChange }: { task: TaskRow; urls: Record<string, string>; mode: 'crew' | 'vendor' | 'enterprise'; jobId?: string; onChange: () => void }) {
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [note, setNote] = useState<string | null>(null)
  const { session } = useAuth()
  const outbox = useOptionalOutbox(mode)
  const input = useRef<HTMLInputElement>(null)
  const kind = useRef<FocusPhotoKind>('pre')
  const open = task.status === 'open'
  const canWork = open && mode !== 'enterprise'
  // Who may reword or remove it follows the database: the vendor side changes the vendor's own tasks, the Enterprise its own.
  const canChange = open && (mode === 'enterprise' ? task.raised_by_side === 'enterprise' : task.raised_by_side !== 'enterprise')
  const [editing, setEditing] = useState(false)
  const [body, setBody] = useState(task.body)
  const [area, setArea] = useState(task.area_name ?? '')

  async function photo(picked: File | undefined) {
    if (!picked) return
    const bad = checkFocusPhoto(picked)
    if (bad) return setProblem(bad)
    setBusy(true)
    const file = await shrinkPhoto(picked)
    setProblem(null)
    setNote(null)
    const k = kind.current
    const path = focusPhotoPath(task.id, k, picked.name)
    if (mode === 'crew' && outbox && jobId && session?.user.id) {
      // The crew's phone may have no signal: the photo is kept and sent later with its original time, like a visit photo.
      try {
        const outcome = await outbox.submit({
          id: crypto.randomUUID(),
          userId: session.user.id,
          jobId,
          areaId: 'focus',
          target: 'focus',
          taskId: task.id,
          kind: k === 'pre' ? 'photo_before' : 'photo_after',
          path,
          mime: file.type || 'image/jpeg',
          blob: file,
          lat: null,
          lng: null,
          takenAt: new Date().toISOString(),
        })
        if (outcome === 'sent') onChange()
        else setNote('Saved on this phone. It will upload as soon as you have a signal.')
      } catch (err) {
        setProblem(friendlyError(err))
      }
      return setBusy(false)
    }
    const up = await supabase().storage.from('focus-evidence').upload(path, file, { contentType: file.type || undefined, upsert: false })
    if (up.error) {
      setBusy(false)
      return setProblem('The photo did not upload. Check your connection and try again.')
    }
    const { error } = await supabase().rpc('set_focus_photo', { p_task: task.id, p_kind: k, p_path: path })
    setBusy(false)
    if (error) return setProblem(error.message)
    onChange()
  }
  function pick(k: FocusPhotoKind) {
    kind.current = k
    if (input.current) {
      input.current.value = ''
      input.current.click()
    }
  }
  async function run(fn: () => PromiseLike<{ error: { message: string } | null }>) {
    setBusy(true)
    setProblem(null)
    const { error } = await fn()
    setBusy(false)
    if (error) return setProblem(error.message)
    onChange()
  }
  const save = () => {
    if (!body.trim()) return setProblem('Say what needs doing.')
    void run(async () => {
      const res = await supabase().rpc('update_focus_task', { p_task: task.id, p_body: body.trim(), p_area: area.trim() || undefined })
      if (!res.error) setEditing(false)
      return res
    })
  }
  const finish = () => {
    if (outbox?.entries.some((e) => e.taskId === task.id)) return setProblem('A photo for this task is still waiting to upload. Finish once it has been sent, which needs a signal.')
    const p = finishProblem(task)
    if (p) return setProblem(p)
    void run(() => supabase().rpc('complete_focus_task', { p_task: task.id, p_job: jobId }))
  }
  return (
    <div className={`card space-y-2 p-4 ${isOverdue(task) ? 'border-alert' : ''}`}>
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <p className="font-semibold">{task.body}</p>
          <p className="text-sm text-ink-2">
            {[task.area_name, mode !== 'crew' ? task.site?.name : null, mode === 'enterprise' ? task.vendor?.name : null].filter(Boolean).join(' · ')}
            {mode !== 'crew' && ` · ${SIDE_LABEL[task.raised_by_side as FocusSide] ?? ''}`}
          </p>
        </div>
        <div className="flex flex-wrap gap-1">
          {task.urgency === 'today' && open && <Badge value="open">Today</Badge>}
          {isOverdue(task) && <Badge value="not_met">Overdue</Badge>}
          {!open && <Badge value={task.status === 'done' ? 'met' : 'cancelled'}>{task.status === 'done' ? `Done ${when(task.done_at)}` : 'Cancelled'}</Badge>}
        </div>
      </div>
      {(task.pre_path || task.post_path) && (
        <div className="flex gap-2">
          {([['Before', task.pre_path], ['After', task.post_path]] as const).map(([label, path]) =>
            path ? (
              <a key={label} href={urls[path]} target="_blank" rel="noreferrer" className="relative shrink-0">
                {urls[path] ? <img src={urls[path]} alt={label} className="size-24 rounded-lg object-cover" /> : <div className="size-24 rounded-lg bg-line" />}
                <span className="absolute bottom-1 left-1 rounded bg-ink/70 px-1.5 text-[10px] font-semibold text-white">{label}</span>
              </a>
            ) : null,
          )}
        </div>
      )}
      {editing && (
        <div className="space-y-2">
          <Field label="What needs doing" htmlFor={`focus-edit-body-${task.id}`}>
            <input id={`focus-edit-body-${task.id}`} className="field" maxLength={300} value={body} onChange={(e) => setBody(e.target.value)} />
          </Field>
          <Field label="Where (optional)" htmlFor={`focus-edit-area-${task.id}`}>
            <input id={`focus-edit-area-${task.id}`} className="field" maxLength={100} value={area} onChange={(e) => setArea(e.target.value)} />
          </Field>
          <div className="flex flex-wrap gap-2">
            <button className="btn btn-primary text-sm" disabled={busy} onClick={save}>
              Save changes
            </button>
            <button
              className="btn btn-ghost text-sm"
              disabled={busy}
              onClick={() => {
                setEditing(false)
                setBody(task.body)
                setArea(task.area_name ?? '')
              }}
            >
              Cancel
            </button>
          </div>
        </div>
      )}
      <ErrorNote message={problem} />
      {note && <p className="rounded-lg bg-tint p-3 text-sm text-primary">{note}</p>}
      {canWork && !editing && (
        <div className="flex flex-wrap gap-2">
          <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => pick('pre')}>
            {task.pre_path ? 'Retake before photo' : 'Before photo'}
          </button>
          <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => pick('post')}>
            {task.post_path ? 'Retake after photo' : 'After photo'}
          </button>
          <button className="btn btn-primary text-sm" disabled={busy} onClick={finish}>
            Done
          </button>
        </div>
      )}
      {canChange && !editing && (
        <div className="flex flex-wrap gap-4">
          <button className="link-action min-h-[44px] text-sm font-semibold" disabled={busy} onClick={() => setEditing(true)}>
            Edit
          </button>
          <button className="link-action min-h-[44px] text-sm font-semibold text-alert" disabled={busy} onClick={() => void run(() => supabase().rpc('cancel_focus_task', { p_task: task.id }))}>
            {mode === 'crew' ? 'Remove task' : 'Cancel task'}
          </button>
        </div>
      )}
      <input ref={input} type="file" accept="image/*" capture="environment" className="hidden" onChange={(e) => void photo(e.target.files?.[0])} />
    </div>
  )
}

/** The crew's photo outbox, only on the crew job sheet (it needs CrewDevice around it). Pro and Enterprise send straight away. */
function useOptionalOutbox(mode: 'crew' | 'vendor' | 'enterprise') {
  // Hooks may not be called conditionally, but `mode` never changes for one card, so this is a stable choice.
  return mode === 'crew' ? useCrewOutbox() : null
}
