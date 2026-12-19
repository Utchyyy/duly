import { createFileRoute } from '@tanstack/react-router'
import { useState } from 'react'
import { Empty } from '#/components/Shells'
import { Badge, ErrorNote, Field, Loading, Section } from '#/components/ui'
import { useAuth } from '#/lib/auth'
import { must, useLoad } from '#/lib/format'
import { METHOD_LABEL } from '#/lib/workplan'
import { supabase } from '#/lib/supabase'
import { useVendor } from '#/lib/vendor'

export const Route = createFileRoute('/pro/protocols')({ component: ProProtocols })

type Draft = {
  id: string | null
  title: string
  surface: string
  contamination: string
  method: string
  steps: string
  dilution: string
  contact: string
  ppe: string
  precautions: string
  areas: string
}
const BLANK: Draft = { id: null, title: '', surface: '', contamination: '', method: '', steps: '', dilution: '', contact: '', ppe: '', precautions: '', areas: '' }

const STATUS_LABEL: Record<string, string> = { draft: 'Draft', pending: 'Waiting for approval', approved: 'Approved', rejected: 'Rejected' }

function ProProtocols() {
  const vendor = useVendor()!
  const { memberships } = useAuth()
  const isAdmin = memberships.some((m) => m.org_id === vendor.id && m.role === 'vendor_admin')
  const [draft, setDraft] = useState<Draft | null>(null)
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [reason, setReason] = useState('')
  const { data, error, reload } = useLoad(async () => {
    const db = supabase()
    const [protocols, links] = await Promise.all([
      db.from('vendor_protocols').select('*').eq('vendor_org_id', vendor.id).order('title'),
      db.from('protocol_links').select('protocol_id, area_name').eq('vendor_org_id', vendor.id).order('area_name'),
    ])
    return { protocols: must(protocols), links: must(links) }
  }, [vendor.id])

  if (error) return <ErrorNote message={error} />
  if (!data) return <Loading />

  async function run(fn: () => Promise<unknown>) {
    setBusy(true)
    setProblem(null)
    try {
      await fn()
      reload()
    } catch (e) {
      setProblem(e instanceof Error ? e.message : String(e))
    } finally {
      setBusy(false)
    }
  }
  const rpc = async (name: 'submit_protocol' | 'delete_protocol', id: string) => {
    const { error: err } = await supabase().rpc(name, { p_id: id })
    if (err) throw new Error(err.message)
  }

  function edit(id: string) {
    const p = data!.protocols.find((x) => x.id === id)!
    setDraft({
      id: p.id,
      title: p.title,
      surface: p.surface ?? '',
      contamination: p.contamination ?? '',
      method: p.method ?? '',
      steps: p.steps,
      dilution: p.dilution ?? '',
      contact: p.contact_minutes == null ? '' : String(p.contact_minutes),
      ppe: p.ppe ?? '',
      precautions: p.precautions ?? '',
      areas: data!.links.filter((l) => l.protocol_id === id).map((l) => l.area_name).join('\n'),
    })
  }

  async function save() {
    const d = draft!
    await run(async () => {
      const db = supabase()
      const { data: id, error: err } = await db.rpc('save_protocol', {
        p_vendor: vendor.id,
        p_id: d.id,
        p_data: { title: d.title, surface: d.surface, contamination: d.contamination, method: d.method, steps: d.steps, dilution: d.dilution, contact_minutes: d.contact, ppe: d.ppe, precautions: d.precautions },
      })
      if (err) throw new Error(err.message)
      const names = d.areas.split('\n').map((x) => x.trim()).filter(Boolean)
      const { error: lerr } = await db.rpc('set_protocol_links', { p_id: id, p_names: names })
      if (lerr) throw new Error(lerr.message)
      setDraft(null)
    })
  }

  const set = (patch: Partial<Draft>) => setDraft((d) => (d ? { ...d, ...patch } : d))

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-3xl">Cleaning protocols</h1>
        <p className="mt-1 max-w-2xl text-sm text-ink-2">
          Your own written method for a surface and a contamination. Your crew see a protocol on the job sheet only once your vendor administrator has approved it, and only on the cleaning areas you link it to. Changing the words of an
          approved protocol sends it back to draft. Your Enterprise and clients never see protocols. Check chemical advice against the product&apos;s safety data sheet before you approve it.
        </p>
      </div>
      <ErrorNote message={problem} />

      <Section title="Protocols" action={<button className="btn btn-primary text-sm" onClick={() => setDraft({ ...BLANK })}>New protocol</button>}>
        {data.protocols.length === 0 ? (
          <Empty title="No protocols yet">Write your first protocol, link it to cleaning areas and have your vendor administrator approve it.</Empty>
        ) : (
          <ul className="divide-y divide-line rounded-lg border border-line bg-white">
            {data.protocols.map((p) => (
              <li key={p.id} className="space-y-2 p-3">
                <div className="flex flex-wrap items-center gap-2">
                  <span className="font-medium">{p.title}</span>
                  <Badge value={p.status}>{STATUS_LABEL[p.status] ?? p.status}</Badge>
                  <span className="text-sm text-ink-2">{[p.surface, p.contamination, p.method ? METHOD_LABEL[p.method as keyof typeof METHOD_LABEL] : null].filter(Boolean).join(' · ')}</span>
                </div>
                <p className="text-sm text-ink-2">
                  Areas: {data.links.filter((l) => l.protocol_id === p.id).map((l) => l.area_name).join(', ') || 'none linked, so the crew will not see it'}
                </p>
                {p.review_note && <p className="text-sm text-alert">Reviewer&apos;s note: {p.review_note}</p>}
                <div className="flex flex-wrap gap-2">
                  <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => edit(p.id)}>Edit</button>
                  {(p.status === 'draft' || p.status === 'rejected') && (
                    <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => void run(() => rpc('submit_protocol', p.id))}>Send for approval</button>
                  )}
                  {p.status === 'pending' && isAdmin && (
                    <>
                      <button className="btn btn-primary text-sm" disabled={busy} onClick={() => void run(async () => { const { error: e } = await supabase().rpc('review_protocol', { p_id: p.id, p_approve: true }); if (e) throw new Error(e.message) })}>Approve</button>
                      <input className="field w-56" aria-label="Reason for rejecting" placeholder="Reason, if rejecting" maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} />
                      <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => void run(async () => { const { error: e } = await supabase().rpc('review_protocol', { p_id: p.id, p_approve: false, p_note: reason }); if (e) throw new Error(e.message); setReason('') })}>Reject</button>
                    </>
                  )}
                  {p.status === 'pending' && !isAdmin && <span className="self-center text-sm text-ink-2">Your vendor administrator decides.</span>}
                  <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => { if (window.confirm('Delete this protocol?')) void run(() => rpc('delete_protocol', p.id)) }}>Delete</button>
                </div>
              </li>
            ))}
          </ul>
        )}
      </Section>

      {draft && (
        <Section title={draft.id ? 'Edit protocol' : 'New protocol'}>
          <div className="grid gap-3 rounded-lg border border-line bg-white p-3 sm:grid-cols-2">
            <Field label="Title" htmlFor="pt-title"><input id="pt-title" className="field" maxLength={120} value={draft.title} onChange={(e) => set({ title: e.target.value })} /></Field>
            <Field label="Method" htmlFor="pt-method">
              <select id="pt-method" className="field" value={draft.method} onChange={(e) => set({ method: e.target.value })}>
                <option value="">Any</option>
                {Object.entries(METHOD_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </Field>
            <Field label="Surface" htmlFor="pt-surface"><input id="pt-surface" className="field" maxLength={120} value={draft.surface} onChange={(e) => set({ surface: e.target.value })} /></Field>
            <Field label="Contamination" htmlFor="pt-cont"><input id="pt-cont" className="field" maxLength={120} value={draft.contamination} onChange={(e) => set({ contamination: e.target.value })} /></Field>
            <div className="sm:col-span-2">
              <Field label="Steps" htmlFor="pt-steps"><textarea id="pt-steps" className="field min-h-[110px] py-2" maxLength={4000} value={draft.steps} onChange={(e) => set({ steps: e.target.value })} /></Field>
            </div>
            <Field label="Product and dilution" htmlFor="pt-dil"><input id="pt-dil" className="field" maxLength={300} value={draft.dilution} onChange={(e) => set({ dilution: e.target.value })} /></Field>
            <Field label="Contact time (minutes)" htmlFor="pt-contact"><input id="pt-contact" className="field" inputMode="numeric" value={draft.contact} onChange={(e) => set({ contact: e.target.value.replace(/\D/g, '') })} /></Field>
            <Field label="PPE" htmlFor="pt-ppe"><input id="pt-ppe" className="field" maxLength={500} value={draft.ppe} onChange={(e) => set({ ppe: e.target.value })} /></Field>
            <Field label="Precautions" htmlFor="pt-prec"><input id="pt-prec" className="field" maxLength={1500} value={draft.precautions} onChange={(e) => set({ precautions: e.target.value })} /></Field>
            <div className="sm:col-span-2">
              <Field label="Cleaning areas it applies to (one name per line)" htmlFor="pt-areas" hint="Matches an area's name or its sub-section's name on your work schedules, in any case.">
                <textarea id="pt-areas" className="field min-h-[80px] py-2" value={draft.areas} onChange={(e) => set({ areas: e.target.value })} />
              </Field>
            </div>
            <div className="flex gap-2 sm:col-span-2">
              <button className="btn btn-primary" disabled={busy || !draft.title.trim() || !draft.steps.trim()} onClick={() => void save()}>Save</button>
              <button className="btn btn-ghost" disabled={busy} onClick={() => setDraft(null)}>Cancel</button>
            </div>
          </div>
        </Section>
      )}
    </div>
  )
}
