import { createFileRoute } from '@tanstack/react-router'
import { useState } from 'react'
import { Empty } from '#/components/Shells'
import { Badge, ErrorNote, Field, Loading, Section } from '#/components/ui'
import { must, useLoad, when } from '#/lib/format'
import { supabase } from '#/lib/supabase'

export const Route = createFileRoute('/admin/erasure')({ component: AdminErasure })

type Req = { id: string; email: string | null; status: string; requested_at: string; decided_at: string | null; decision_note: string | null; has_account: boolean; blocker: string | null }

function AdminErasure() {
  const { data, error, reload } = useLoad(async () => must(await supabase().rpc('admin_erasure_requests')), [])
  if (error && !data) return <ErrorNote message={error} />
  if (!data) return <Loading />
  const open = data.filter((r) => r.status === 'requested')
  const decided = data.filter((r) => r.status !== 'requested')
  return (
    <div className="space-y-8">
      <div>
        <h1 className="text-3xl">Erasure requests</h1>
        <p className="mt-1 max-w-2xl text-sm text-ink-2">
          People ask on their Account page for their account and data to be erased. Carrying one out deletes the account, the profile, the notifications, the place in any organisation, any labour-exchange profile and
          DBS application, and any personal check. Records that are part of a visit (a photo, a tick, a complaint) stay, without the person&apos;s name. Payments and the audit trail stay too. It cannot be undone.
          Someone who is the only owner or vendor administrator of an organisation with work in progress cannot be erased until another is added: decline with that reason.
        </p>
      </div>
      <Section title={`Waiting (${open.length})`}>
        {open.length === 0 ? (
          <Empty title="Nothing waiting">Requests appear here when a person asks.</Empty>
        ) : (
          <div className="space-y-3">
            {open.map((r) => (
              <RequestCard key={r.id} req={r} onChange={reload} />
            ))}
          </div>
        )}
      </Section>
      {decided.length > 0 && (
        <Section title="Decided">
          <div className="space-y-2">
            {decided.map((r) => (
              <div key={r.id} className="card flex flex-wrap items-center justify-between gap-2 p-4 text-sm">
                <span>
                  Asked {when(r.requested_at)}
                  {r.decided_at ? ` · decided ${when(r.decided_at)}` : ''}
                  {r.decision_note ? ` · ${r.decision_note}` : ''}
                </span>
                <Badge value={r.status === 'done' ? 'met' : 'open'}>{r.status === 'done' ? 'Erased' : r.status === 'declined' ? 'Declined' : 'Withdrawn'}</Badge>
              </div>
            ))}
          </div>
        </Section>
      )}
    </div>
  )
}

function RequestCard({ req, onChange }: { req: Req; onChange: () => void }) {
  const [step, setStep] = useState<'idle' | 'erase' | 'decline'>('idle')
  const [reason, setReason] = useState('')
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)

  async function run(fn: () => PromiseLike<{ error: { message: string } | null }>) {
    setBusy(true)
    setProblem(null)
    const { error } = await fn()
    setBusy(false)
    if (error) return setProblem(error.message)
    setStep('idle')
    onChange()
  }

  return (
    <div className={`card space-y-3 p-4 ${req.blocker ? 'border-alert' : ''}`}>
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div>
          <p className="font-semibold break-all">{req.email ?? 'No email on the request'}</p>
          <p className="text-sm text-ink-2">Asked {when(req.requested_at)}</p>
        </div>
        {!req.has_account && <Badge value="expired">No account left</Badge>}
      </div>
      {req.blocker && <p className="rounded-lg bg-alert-bg p-3 text-sm text-alert">Cannot be erased yet. {req.blocker}</p>}
      <ErrorNote message={problem} />
      {step === 'idle' && (
        <div className="flex flex-wrap gap-2">
          <button className="btn btn-primary text-sm" disabled={busy || !!req.blocker || !req.has_account} onClick={() => setStep('erase')}>
            Erase this account
          </button>
          <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => setStep('decline')}>
            Decline with a reason
          </button>
        </div>
      )}
      {step === 'erase' && (
        <div className="space-y-2 rounded-lg bg-alert-bg p-3">
          <p className="text-sm text-alert">This deletes the account and what hangs off it. It cannot be undone.</p>
          <div className="flex flex-wrap gap-2">
            <button className="btn btn-primary text-sm" disabled={busy} onClick={() => void run(() => supabase().rpc('admin_complete_erasure', { p_request: req.id }))}>
              {busy ? 'Erasing…' : 'Yes, erase it'}
            </button>
            <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => setStep('idle')}>
              Cancel
            </button>
          </div>
        </div>
      )}
      {step === 'decline' && (
        <div className="space-y-2">
          <Field label="Why (the person will see this)" htmlFor={`why-${req.id}`}>
            <input id={`why-${req.id}`} className="field" maxLength={300} value={reason} onChange={(e) => setReason(e.target.value)} />
          </Field>
          <div className="flex flex-wrap gap-2">
            <button className="btn btn-primary text-sm" disabled={busy || reason.trim().length < 5} onClick={() => void run(() => supabase().rpc('admin_decline_erasure', { p_request: req.id, p_reason: reason }))}>
              Decline
            </button>
            <button className="btn btn-ghost text-sm" disabled={busy} onClick={() => setStep('idle')}>
              Cancel
            </button>
          </div>
        </div>
      )}
    </div>
  )
}
