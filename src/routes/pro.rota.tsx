import { createFileRoute } from '@tanstack/react-router'
import { useRef, useState } from 'react'
import { Empty } from '#/components/Shells'
import { Badge, ErrorNote, Field, Loading, Section } from '#/components/ui'
import { label, must, useLoad } from '#/lib/format'
import { MAX_IMPORT_BYTES, WEEKDAYS, WEEKDAY_LABEL, leaveProblem, leaveResultText, leaveText, rollingText, rotaRowsFromCsv, rotaTemplate, slotsByDay, toggleDay } from '#/lib/rota'
import type { ImportRow, Weekday } from '#/lib/rota'
import { supabase } from '#/lib/supabase'
import { useVendor } from '#/lib/vendor'

export const Route = createFileRoute('/pro/rota')({ component: ProRota })

function ProRota() {
  const vendor = useVendor()!
  const { data, error, reload } = useLoad(async () => {
    const db = supabase()
    const [contracts, slots, members, leave, away, coverage] = await Promise.all([
      db
        .from('contracts')
        .select('id, roll_ahead_weeks, crew_size, ends_on, buyer:organisations!contracts_buyer_org_id_fkey(name), site:sites(name, town)')
        .eq('vendor_org_id', vendor.id)
        .eq('status', 'active')
        .order('created_at', { ascending: false }),
      db.from('rota_slots').select('id, contract_id, user_id, weekday, role').eq('vendor_org_id', vendor.id).order('created_at'),
      db.rpc('org_member_emails', { p_org: vendor.id }),
      db.from('crew_leave').select('id, user_id, starts_on, ends_on, note').eq('vendor_org_id', vendor.id).order('starts_on'),
      db.from('crew_unavailable_days').select('user_id, weekday').eq('vendor_org_id', vendor.id),
      db.rpc('rota_coverage', { p_vendor: vendor.id }),
    ])
    return { contracts: must(contracts), slots: must(slots), cleaners: must(members).filter((m) => m.role === 'operative'), leave: must(leave), away: must(away), coverage: must(coverage) }
  }, [vendor.id])

  if (error && !data) return <ErrorNote message={error} />
  if (!data) return <Loading />
  const nameOf = (id: string) => {
    const m = data.cleaners.find((c) => c.user_id === id)
    return m ? m.full_name || m.email : 'Former cleaner'
  }

  return (
    <div className="space-y-8">
      <div>
        <h1 className="text-3xl">Rota</h1>
        <p className="mt-1 max-w-2xl text-sm text-ink-2">
          Who normally cleans each contract on each weekday. Every visit booked for a contract is given that day&apos;s crew, and changing the rota changes the visits that have not started.
          Your Enterprise does not see it. You can also keep a contract booked weeks ahead automatically.
        </p>
      </div>
      <RotaImport vendorId={vendor.id} onDone={reload} />
      <Section title="Cleaners: leave and days they cannot work">
        {data.cleaners.length === 0 ? (
          <Empty title="No cleaners in your team yet">Add cleaners under Team, then record their leave here.</Empty>
        ) : (
          <div className="space-y-3">
            {data.cleaners.map((c) => (
              <CleanerCard
                key={c.user_id}
                vendorId={vendor.id}
                cleaner={{ id: c.user_id, name: c.full_name || c.email }}
                away={data.away.filter((a) => a.user_id === c.user_id).map((a) => a.weekday)}
                leave={data.leave.filter((l) => l.user_id === c.user_id)}
                onChange={reload}
              />
            ))}
          </div>
        )}
      </Section>
      {data.contracts.length === 0 ? (
        <Empty title="No active contracts">When a client accepts your quote, its contract appears here to build a rota for.</Empty>
      ) : (
        data.contracts.map((c) => (
          <Section key={c.id} title={`${c.site?.name ?? 'Site'}${c.site?.town ? `, ${c.site.town}` : ''}`}>
            <ContractRota
              contract={c}
              clientName={c.buyer?.name ?? 'Client'}
              slots={data.slots.filter((s) => s.contract_id === c.id)}
              coverage={data.coverage.filter((v) => v.contract_id === c.id)}
              cleaners={data.cleaners.map((m) => ({ id: m.user_id, name: m.full_name || m.email }))}
              nameOf={nameOf}
              onChange={reload}
            />
          </Section>
        ))
      )}
    </div>
  )
}

type Contract = { id: string; roll_ahead_weeks: number; crew_size: number; ends_on: string | null }
type Coverage = { weekday: string; assigned: number; needed: number }
type Slot = { id: string; user_id: string; weekday: string; role: string }

function ContractRota({ contract, clientName, slots, coverage, cleaners, nameOf, onChange }: { contract: Contract; clientName: string; slots: Slot[]; coverage: Coverage[]; cleaners: { id: string; name: string }[]; nameOf: (id: string) => string; onChange: () => void }) {
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [note, setNote] = useState<string | null>(null)
  const byDay = slotsByDay(slots)

  async function run(fn: () => PromiseLike<{ error: { message: string } | null }>, done?: string) {
    setBusy(true)
    setProblem(null)
    setNote(null)
    const { error } = await fn()
    setBusy(false)
    if (error) return setProblem(error.message)
    if (done) setNote(done)
    onChange()
  }

  return (
    <div className="card space-y-4 p-4">
      <p className="text-sm text-ink-2">
        {clientName}
        {contract.ends_on ? ` · ends ${contract.ends_on}` : ''}
      </p>
      <div className="flex flex-wrap items-center gap-3">
        <Field label="Keep booked ahead" htmlFor={`roll-${contract.id}`}>
          <select
            id={`roll-${contract.id}`}
            className="field"
            value={contract.roll_ahead_weeks}
            disabled={busy}
            onChange={async (e) => {
              setBusy(true)
              setProblem(null)
              setNote(null)
              const weeks = Number(e.target.value)
              const { data, error } = await supabase().rpc('set_contract_rolling', { p_contract: contract.id, p_weeks: weeks })
              setBusy(false)
              if (error) return setProblem(error.message)
              setNote(weeks === 0 ? 'Rolling is off.' : `Rolling is on: ${data ?? 0} new visit${data === 1 ? '' : 's'} booked now.`)
              onChange()
            }}
          >
            <option value={0}>Off</option>
            {[1, 2, 3, 4, 6, 8, 12].map((w) => (
              <option key={w} value={w}>
                {w} week{w === 1 ? '' : 's'}
              </option>
            ))}
          </select>
        </Field>
        <p className="max-w-md text-sm text-ink-2">{rollingText(contract.roll_ahead_weeks)}</p>
      </div>
      <div className="flex flex-wrap items-center gap-3">
        <Field label="Cleaners on each visit" htmlFor={`crew-${contract.id}`}>
          <select
            id={`crew-${contract.id}`}
            className="field"
            value={contract.crew_size}
            disabled={busy}
            onChange={(e) => void run(() => supabase().rpc('set_contract_crew_size', { p_contract: contract.id, p_size: Number(e.target.value) }), 'Crew size saved.')}
          >
            {Array.from({ length: 10 }, (_, i) => i + 1).map((n) => (
              <option key={n} value={n}>
                {n}
              </option>
            ))}
          </select>
        </Field>
        <p className="max-w-md text-sm text-ink-2">Each weekday below shows how many of these are on the rota. A visit with fewer on it is flagged on the Dispatch board.</p>
      </div>
      <ErrorNote message={problem} />
      {note && <p className="rounded-lg bg-tint p-3 text-sm text-primary">{note}</p>}
      <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
        {WEEKDAYS.map((d) => (
          <DayCell key={d} contractId={contract.id} day={d} slots={byDay[d]} cover={coverage.find((v) => v.weekday === d) ?? null} cleaners={cleaners} nameOf={nameOf} busy={busy} run={run} />
        ))}
      </div>
    </div>
  )
}

function DayCell({
  contractId,
  day,
  cover,
  slots,
  cleaners,
  nameOf,
  busy,
  run,
}: {
  contractId: string
  day: Weekday
  cover: Coverage | null
  slots: Slot[]
  cleaners: { id: string; name: string }[]
  nameOf: (id: string) => string
  busy: boolean
  run: (fn: () => PromiseLike<{ error: { message: string } | null }>, done?: string) => Promise<void>
}) {
  const [who, setWho] = useState('')
  const [role, setRole] = useState<'lead' | 'crew'>('crew')
  const free = cleaners.filter((c) => !slots.some((s) => s.user_id === c.id))
  return (
    <div className="space-y-2 rounded-xl border border-line p-3">
      <h3 className="text-base">{WEEKDAY_LABEL[day]}</h3>
      {cover && (
        <p className={`text-sm font-medium ${cover.assigned < cover.needed ? 'text-alert' : 'text-primary'}`}>
          {cover.assigned} of {cover.needed} cleaner{cover.needed === 1 ? '' : 's'}
          {cover.assigned < cover.needed ? ' · short' : ''}
        </p>
      )}
      {slots.length === 0 ? (
        <p className="text-sm text-ink-2">Nobody yet</p>
      ) : (
        <ul className="space-y-1">
          {slots.map((s) => (
            <li key={s.id} className="flex flex-wrap items-center justify-between gap-2 text-sm">
              <span>
                {nameOf(s.user_id)} {s.role === 'lead' && <Badge value="open">Lead</Badge>}
              </span>
              <button className="link-action text-sm font-semibold text-alert" disabled={busy} aria-label={`Remove ${nameOf(s.user_id)} from ${WEEKDAY_LABEL[day]}`} onClick={() => void run(() => supabase().rpc('clear_rota_slot', { p_slot: s.id }))}>
                Remove
              </button>
            </li>
          ))}
        </ul>
      )}
      {free.length > 0 && (
        <div className="space-y-2">
          <select className="field" aria-label={`Add a cleaner on ${WEEKDAY_LABEL[day]}`} value={who} onChange={(e) => setWho(e.target.value)}>
            <option value="">Add a cleaner…</option>
            {free.map((c) => (
              <option key={c.id} value={c.id}>
                {c.name}
              </option>
            ))}
          </select>
          {who && (
            <div className="flex flex-wrap gap-2">
              <select className="field w-auto" aria-label="Role" value={role} onChange={(e) => setRole(e.target.value as 'lead' | 'crew')}>
                <option value="crew">{label('crew')}</option>
                <option value="lead">{label('lead')}</option>
              </select>
              <button
                className="btn btn-primary text-sm"
                disabled={busy}
                onClick={async () => {
                  await run(() => supabase().rpc('set_rota_slot', { p_contract: contractId, p_user: who, p_weekday: day, p_role: role }))
                  setWho('')
                }}
              >
                Add
              </button>
            </div>
          )}
        </div>
      )}
    </div>
  )
}

type Check = { line: number; ok: boolean; message: string }

/** Import a rota from a CSV file: check every row first, show what is wrong, and save only when all rows pass. */
function RotaImport({ vendorId, onDone }: { vendorId: string; onDone: () => void }) {
  const input = useRef<HTMLInputElement>(null)
  const [rows, setRows] = useState<ImportRow[] | null>(null)
  const [checks, setChecks] = useState<Check[] | null>(null)
  const [fileName, setFileName] = useState('')
  const [problem, setProblem] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [done, setDone] = useState<string | null>(null)

  async function choose(file: File | undefined) {
    if (!file) return
    setProblem(null)
    setDone(null)
    setChecks(null)
    setRows(null)
    if (file.size > MAX_IMPORT_BYTES) return setProblem('That file is too big for a rota. Split it and import it in parts.')
    const parsed = rotaRowsFromCsv(await file.text())
    if (parsed.problem) return setProblem(parsed.problem)
    setFileName(file.name)
    setRows(parsed.rows)
    setBusy(true)
    const { data, error } = await supabase().rpc('import_rota', { p_vendor: vendorId, p_rows: parsed.rows, p_dry_run: true })
    setBusy(false)
    if (error) return setProblem(error.message)
    setChecks(data)
  }

  async function save() {
    if (!rows) return
    setBusy(true)
    setProblem(null)
    const { data, error } = await supabase().rpc('import_rota', { p_vendor: vendorId, p_rows: rows, p_dry_run: false })
    setBusy(false)
    if (error) return setProblem(error.message)
    if (data.some((c) => !c.ok)) return setChecks(data)
    setDone(`${data.length} rota line${data.length === 1 ? '' : 's'} saved.`)
    setRows(null)
    setChecks(null)
    onDone()
  }

  function template() {
    const url = URL.createObjectURL(new Blob([rotaTemplate()], { type: 'text/csv;charset=utf-8' }))
    const a = document.createElement('a')
    a.href = url
    a.download = 'duly-rota-template.csv'
    a.click()
    URL.revokeObjectURL(url)
  }

  const bad = checks?.filter((c) => !c.ok) ?? []
  return (
    <Section title="Import a rota">
      <div className="card space-y-3 p-4">
        <p className="text-sm text-ink-2">
          A CSV file with the columns <strong>site</strong>, <strong>weekday</strong>, <strong>email</strong> and (optionally) <strong>role</strong> (lead or crew). Every line is checked first; nothing is saved
          unless all of them pass. Cleaners are matched by email within your own team.
        </p>
        <div className="flex flex-wrap gap-2">
          <button className="btn btn-ghost text-sm" onClick={() => input.current?.click()} disabled={busy}>
            Choose a file
          </button>
          <button className="btn btn-ghost text-sm" onClick={template}>
            Download a template
          </button>
        </div>
        <input ref={input} type="file" accept=".csv,text/csv" className="hidden" aria-label="Rota file" onChange={(e) => void choose(e.target.files?.[0])} />
        <ErrorNote message={problem} />
        {done && <p className="rounded-lg bg-tint p-3 text-sm text-primary">{done}</p>}
        {checks && rows && (
          <div className="space-y-3">
            <p className="text-sm font-semibold">
              {fileName}: {checks.length - bad.length} of {checks.length} line{checks.length === 1 ? '' : 's'} ready
            </p>
            {bad.length > 0 && (
              <ul className="space-y-1 rounded-lg bg-alert-bg p-3 text-sm text-alert">
                {bad.map((c) => (
                  <li key={c.line}>
                    Line {c.line}: {c.message}
                  </li>
                ))}
              </ul>
            )}
            {bad.length === 0 ? (
              <button className="btn btn-primary" disabled={busy} onClick={() => void save()}>
                {busy ? 'Saving…' : `Save ${checks.length} line${checks.length === 1 ? '' : 's'}`}
              </button>
            ) : (
              <p className="text-sm text-ink-2">Fix these in the file and choose it again. Nothing has been saved.</p>
            )}
          </div>
        )}
      </div>
    </Section>
  )
}

type LeaveRow = { id: string; user_id: string; starts_on: string; ends_on: string; note: string | null }

/** One cleaner: the weekdays they cannot work, and their leave (current and coming, not past). */
function CleanerCard({ vendorId, cleaner, away, leave, onChange }: { vendorId: string; cleaner: { id: string; name: string }; away: string[]; leave: LeaveRow[]; onChange: () => void }) {
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [note, setNote] = useState<string | null>(null)
  const [from, setFrom] = useState('')
  const [to, setTo] = useState('')
  const [why, setWhy] = useState('')
  const today = new Date().toISOString().slice(0, 10)
  const upcoming = leave.filter((l) => l.ends_on >= today)

  async function days(day: (typeof WEEKDAYS)[number]) {
    setBusy(true)
    setProblem(null)
    setNote(null)
    const { error } = await supabase().rpc('set_unavailable_days', { p_vendor: vendorId, p_user: cleaner.id, p_days: toggleDay(away, day) })
    setBusy(false)
    if (error) return setProblem(error.message)
    onChange()
  }
  async function addLeave() {
    const bad = leaveProblem(from, to)
    if (bad) return setProblem(bad)
    setBusy(true)
    setProblem(null)
    setNote(null)
    const { data, error } = await supabase().rpc('add_crew_leave', { p_vendor: vendorId, p_user: cleaner.id, p_from: from, p_to: to, p_note: why.trim() || undefined })
    setBusy(false)
    if (error) return setProblem(error.message)
    setNote(leaveResultText(data ?? 0))
    setFrom('')
    setTo('')
    setWhy('')
    onChange()
  }
  async function removeLeave(id: string) {
    setBusy(true)
    setProblem(null)
    setNote(null)
    const { error } = await supabase().rpc('remove_crew_leave', { p_leave: id })
    setBusy(false)
    if (error) return setProblem(error.message)
    onChange()
  }

  return (
    <div className="card space-y-3 p-4">
      <h3 className="break-words text-base [overflow-wrap:anywhere]">{cleaner.name}</h3>
      <div>
        <p className="text-sm text-ink-2">Cannot work on</p>
        <div className="mt-1 flex flex-wrap gap-1" role="group" aria-label={`Days ${cleaner.name} cannot work`}>
          {WEEKDAYS.map((d) => (
            <button key={d} className={`btn text-sm ${away.includes(d) ? 'btn-primary' : 'btn-ghost'}`} aria-pressed={away.includes(d)} aria-label={`${WEEKDAY_LABEL[d]}${away.includes(d) ? ', cannot work' : ''}`} disabled={busy} onClick={() => void days(d)}>
              {WEEKDAY_LABEL[d].slice(0, 3)}
            </button>
          ))}
        </div>
      </div>
      <div className="space-y-2">
        <p className="text-sm text-ink-2">Leave</p>
        {upcoming.length === 0 ? (
          <p className="text-sm text-ink-2">None booked</p>
        ) : (
          <ul className="space-y-1">
            {upcoming.map((l) => (
              <li key={l.id} className="flex flex-wrap items-center justify-between gap-2 text-sm">
                <span>
                  {leaveText(l.starts_on, l.ends_on)}
                  {l.note ? ` · ${l.note}` : ''}
                </span>
                <button className="link-action text-sm font-semibold text-alert" disabled={busy} aria-label={`Remove ${cleaner.name}'s leave ${leaveText(l.starts_on, l.ends_on)}`} onClick={() => void removeLeave(l.id)}>
                  Remove
                </button>
              </li>
            ))}
          </ul>
        )}
        <div className="grid gap-2 sm:grid-cols-[repeat(2,minmax(0,10rem))_1fr_auto] sm:items-end">
          <Field label="First day" htmlFor={`from-${cleaner.id}`}>
            <input id={`from-${cleaner.id}`} type="date" className="field" value={from} onChange={(e) => setFrom(e.target.value)} />
          </Field>
          <Field label="Last day" htmlFor={`to-${cleaner.id}`}>
            <input id={`to-${cleaner.id}`} type="date" className="field" value={to} min={from || undefined} onChange={(e) => setTo(e.target.value)} />
          </Field>
          <Field label="Note (only you see it)" htmlFor={`why-${cleaner.id}`}>
            <input id={`why-${cleaner.id}`} className="field" maxLength={200} value={why} onChange={(e) => setWhy(e.target.value)} placeholder="e.g. Holiday" />
          </Field>
          <button className="btn btn-primary" disabled={busy} onClick={() => void addLeave()}>
            Add leave
          </button>
        </div>
      </div>
      <ErrorNote message={problem} />
      {note && <p className="rounded-lg bg-tint p-3 text-sm text-primary">{note}</p>}
    </div>
  )
}
