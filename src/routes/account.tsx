import { Link, createFileRoute } from '@tanstack/react-router'
import { useEffect, useState } from 'react'
import type { FormEvent } from 'react'
import { AreaLinks } from '#/components/BuyerHome'
import { Gate } from '#/components/Gate'
import { PortalShell } from '#/components/Shells'
import { ErrorNote, Field } from '#/components/ui'
import { useAuth } from '#/lib/auth'
import { useLoad, must } from '#/lib/format'
import { erasureStatusText, exportFileName, profileProblem } from '#/lib/privacy'
import { supabase } from '#/lib/supabase'

export const Route = createFileRoute('/account')({
  head: () => ({ meta: [{ title: 'Your account · Duly' }] }),
  component: AccountPage,
})

function AccountPage() {
  return (
    <PortalShell>
      <Gate allowSignUp signInHeading="Sign in">
        <Account />
      </Gate>
    </PortalShell>
  )
}

function Account() {
  const { session, refresh, signOut } = useAuth()
  const hasPassword = Boolean(session?.user.user_metadata.has_password)
  const [password, setPassword] = useState('')
  const [confirm, setConfirm] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [done, setDone] = useState(false)

  async function save(e: FormEvent) {
    e.preventDefault()
    setError(null)
    setDone(false)
    if (password.length < 8) return setError('Use at least 8 characters.')
    if (password !== confirm) return setError('The two passwords don’t match.')
    setBusy(true)
    const { error: err } = await supabase().auth.updateUser({ password, data: { has_password: true } })
    setBusy(false)
    if (err) return setError(err.message)
    setPassword('')
    setConfirm('')
    setDone(true)
    await refresh()
  }

  return (
    <div className="space-y-6">
      <AreaLinks />
      <div>
        <h1 className="text-3xl">Your account</h1>
        <p className="mt-1 text-ink-2">{session?.user.email}</p>
      </div>
      <form onSubmit={save} className="card space-y-4 p-5">
        <h2 className="text-xl">{hasPassword ? 'Change your password' : 'Set a password'}</h2>
        <p className="text-sm text-ink-2">
          With a password you can sign in straight away on any device, without waiting for a code. You stay signed in on this
          device until you sign out.
        </p>
        <Field label="New password" htmlFor="new-password" hint="At least 8 characters.">
          <input
            id="new-password"
            type="password"
            autoComplete="new-password"
            required
            className="field"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
          />
        </Field>
        <Field label="Type it again" htmlFor="confirm-password">
          <input
            id="confirm-password"
            type="password"
            autoComplete="new-password"
            required
            className="field"
            value={confirm}
            onChange={(e) => setConfirm(e.target.value)}
          />
        </Field>
        <ErrorNote message={error} />
        {done && <p className="rounded-lg bg-tint p-3 text-sm text-primary">Saved. Next time, choose “Password” when you sign in.</p>}
        <button className="btn btn-primary" disabled={busy}>
          {busy ? 'Saving…' : 'Save password'}
        </button>
      </form>
      <YourDetails />
      <NotificationSettings />
      <YourData />
      <button className="btn btn-ghost" onClick={() => void signOut()}>
        Sign out
      </button>
    </div>
  )
}

const MUTABLE: { code: string; text: string }[] = [
  { code: 'quotes', text: 'Quotes' },
  { code: 'jobs', text: 'Cleans and crew' },
  { code: 'payments', text: 'Payments' },
  { code: 'shifts', text: 'Shifts' },
  { code: 'verification', text: 'Verification and DBS' },
  { code: 'reminders', text: 'Reminders' },
]

/** Email choices. Everything always appears in the notifications inbox; this only controls email. */
function NotificationSettings() {
  const { session } = useAuth()
  const userId = session?.user.id ?? ''
  const { data, error } = useLoad(async () => {
    const res = await supabase().from('notification_settings').select('email_enabled, email_muted').eq('user_id', userId).maybeSingle()
    return { settings: must({ data: res.data ?? { email_enabled: true, email_muted: [] as string[] }, error: res.error }) }
  }, [userId])
  const [enabled, setEnabled] = useState(true)
  const [muted, setMuted] = useState<string[]>([])
  const [busy, setBusy] = useState(false)
  const [saved, setSaved] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)

  useEffect(() => {
    if (data) {
      setEnabled(data.settings.email_enabled)
      setMuted(data.settings.email_muted)
    }
  }, [data])

  async function save(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setSaved(false)
    setProblem(null)
    const { error: err } = await supabase()
      .from('notification_settings')
      .upsert({ user_id: userId, email_enabled: enabled, email_muted: muted, updated_at: new Date().toISOString() })
    setBusy(false)
    if (err) return setProblem('We could not save that. Please try again.')
    setSaved(true)
  }

  const toggle = (code: string) => setMuted((cur) => (cur.includes(code) ? cur.filter((c) => c !== code) : [...cur, code]))

  return (
    <form onSubmit={save} className="card space-y-4 p-5">
      <h2 className="text-xl">Notifications</h2>
      <p className="text-sm text-ink-2">
        Everything appears under the bell. These choices are only for email. Problems and disputes are always emailed, because they
        have deadlines.
      </p>
      <ErrorNote message={error ?? problem} />
      <label className="flex min-h-[44px] items-center gap-3">
        <input type="checkbox" className="size-5 accent-[var(--color-primary)]" checked={enabled} onChange={(e) => setEnabled(e.target.checked)} />
        <span className="font-medium">Email me about things that need my attention</span>
      </label>
      <fieldset className="space-y-1" disabled={!enabled}>
        <legend className="mb-1 text-sm font-medium text-ink-2">Email me about</legend>
        {MUTABLE.map((c) => (
          <label key={c.code} className="flex min-h-[44px] items-center gap-3">
            <input type="checkbox" className="size-5 accent-[var(--color-primary)]" checked={!muted.includes(c.code)} onChange={() => toggle(c.code)} />
            <span>{c.text}</span>
          </label>
        ))}
      </fieldset>
      {saved && <p className="rounded-lg bg-tint p-3 text-sm text-primary">Saved.</p>}
      <button className="btn btn-primary" disabled={busy}>
        {busy ? 'Saving…' : 'Save notification settings'}
      </button>
    </form>
  )
}

/** The person's own name and phone number. */
function YourDetails() {
  const { session } = useAuth()
  const userId = session?.user.id ?? ''
  const { data, error, reload } = useLoad(async () => {
    const res = await supabase().from('profiles').select('full_name, phone').eq('id', userId).maybeSingle()
    return must({ data: res.data ?? { full_name: '', phone: '' }, error: res.error })
  }, [userId])
  const [name, setName] = useState('')
  const [phone, setPhone] = useState('')
  const [busy, setBusy] = useState(false)
  const [saved, setSaved] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  useEffect(() => {
    if (data) {
      setName(data.full_name ?? '')
      setPhone(data.phone ?? '')
    }
  }, [data])

  async function save(e: FormEvent) {
    e.preventDefault()
    setSaved(false)
    const bad = profileProblem(name, phone)
    if (bad) return setProblem(bad)
    setBusy(true)
    setProblem(null)
    const { error: err } = await supabase().from('profiles').update({ full_name: name.trim(), phone: phone.trim() || null }).eq('id', userId)
    setBusy(false)
    if (err) return setProblem('We could not save that. Please try again.')
    setSaved(true)
    reload()
  }

  return (
    <form onSubmit={save} className="card space-y-4 p-5">
      <h2 className="text-xl">Your details</h2>
      <p className="text-sm text-ink-2">The name and phone number your organisation sees. Your email is how you sign in.</p>
      <ErrorNote message={error} />
      <Field label="Your name" htmlFor="profile-name">
        <input id="profile-name" className="field" autoComplete="name" maxLength={120} value={name} onChange={(e) => setName(e.target.value)} />
      </Field>
      <Field label="Phone number (optional)" htmlFor="profile-phone">
        <input id="profile-phone" className="field" type="tel" autoComplete="tel" maxLength={30} value={phone} onChange={(e) => setPhone(e.target.value)} />
      </Field>
      <ErrorNote message={problem} />
      {saved && <p className="rounded-lg bg-tint p-3 text-sm text-primary">Saved.</p>}
      <button className="btn btn-primary" disabled={busy}>
        {busy ? 'Saving…' : 'Save details'}
      </button>
    </form>
  )
}

/** Download everything held about the person, and ask for the account to be erased. */
function YourData() {
  const { data, error, reload } = useLoad(async () => {
    const rows = must(await supabase().from('erasure_requests').select('id, status, requested_at, decided_at, decision_note').order('requested_at', { ascending: false }).limit(1))
    return rows[0] ?? null
  }, [])
  const [busy, setBusy] = useState(false)
  const [problem, setProblem] = useState<string | null>(null)
  const [sure, setSure] = useState(false)
  const status = erasureStatusText(data ?? null)

  async function download() {
    setBusy(true)
    setProblem(null)
    const { data: doc, error: err } = await supabase().rpc('my_data_export')
    setBusy(false)
    if (err) return setProblem('We could not prepare your data. Please try again.')
    const url = URL.createObjectURL(new Blob([JSON.stringify(doc, null, 2)], { type: 'application/json' }))
    const a = document.createElement('a')
    a.href = url
    a.download = exportFileName()
    a.click()
    URL.revokeObjectURL(url)
  }
  async function ask() {
    setBusy(true)
    setProblem(null)
    const { error: err } = await supabase().rpc('request_erasure')
    setBusy(false)
    if (err) return setProblem('We could not send that. Please try again.')
    setSure(false)
    reload()
  }
  async function withdraw() {
    setBusy(true)
    setProblem(null)
    const { error: err } = await supabase().rpc('withdraw_erasure_request')
    setBusy(false)
    if (err) return setProblem('We could not withdraw that. Please try again.')
    reload()
  }

  return (
    <section className="card space-y-4 p-5" aria-labelledby="your-data">
      <h2 id="your-data" className="text-xl">
        Your data
      </h2>
      <p className="text-sm text-ink-2">See what Duly holds about you, and ask for it to be erased.</p>
      <Link to="/privacy" className="link-action text-sm font-semibold text-primary underline">
        How Duly handles your data
      </Link>
      <ErrorNote message={error ?? problem} />
      <div className="space-y-1">
        <button className="btn btn-ghost" disabled={busy} onClick={() => void download()}>
          Download my data
        </button>
        <p className="text-xs text-ink-2">A file of your details, visits, photos you took, problems you reported and more. Photo files themselves are not in it, only where they are kept.</p>
      </div>
      <div className="space-y-2 border-t border-line pt-4">
        <h3 className="text-base">Erase my account</h3>
        {status && <p className="rounded-lg bg-tint p-3 text-sm text-primary">{status.text}</p>}
        {status?.open ? (
          <button className="btn btn-ghost" disabled={busy} onClick={() => void withdraw()}>
            Withdraw my request
          </button>
        ) : (
          <>
            <p className="text-sm text-ink-2">
              Duly staff carry this out. It deletes your account, your profile, your notifications and your place in any organisation. Records that are part of a visit (a photo, a tick, a complaint) stay, without your
              name. It cannot be undone. If you are the only administrator of an organisation that still has work in progress, add another first.
            </p>
            <label className="flex min-h-[44px] items-center gap-2 text-sm">
              <input type="checkbox" className="size-5" checked={sure} onChange={(e) => setSure(e.target.checked)} /> I understand this cannot be undone
            </label>
            <button className="btn btn-ghost text-alert" disabled={busy || !sure} onClick={() => void ask()}>
              Ask for my account to be erased
            </button>
          </>
        )}
      </div>
    </section>
  )
}
