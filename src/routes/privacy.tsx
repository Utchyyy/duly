import { Link, createFileRoute } from '@tanstack/react-router'
import { AppShell } from '#/components/Shells'
import { HOW_LONG, NOTICE_STATUS, WHAT_WE_HOLD, WHERE_IT_GOES, YOUR_RIGHTS, privacyContact } from '#/lib/privacy'

export const Route = createFileRoute('/privacy')({
  head: () => ({ meta: [{ title: 'Privacy · Duly' }] }),
  component: Privacy,
})

/** The privacy notice. Open to everyone, signed in or not. The content is in src/lib/privacy.ts, drawn from the DPIA. */
function Privacy() {
  const contact = privacyContact()
  return (
    <AppShell wide>
      <article className="mx-auto max-w-3xl space-y-8">
        <header className="space-y-2">
          <h1 className="text-4xl">How Duly handles your data</h1>
          <p className="text-lg text-ink-2">
            Duly shows an Enterprise, its cleaning vendors and the people at each site which vendor cleaned which site, when, to what standard and with what evidence. To do that it holds some personal data. This
            page says what, why, who sees it, who else handles it, how long it is kept and what you can do.
          </p>
          {NOTICE_STATUS === 'draft' && (
            <p role="note" className="rounded-lg bg-alert-bg p-3 text-sm text-alert">
              This notice is a draft. The wording and the periods below are proposals that Duly&apos;s data protection lead is still reviewing, so they may change.
            </p>
          )}
        </header>

        <section className="space-y-3" aria-labelledby="hold">
          <h2 id="hold" className="text-2xl">
            What we hold, and about whom
          </h2>
          <dl className="space-y-3">
            {WHAT_WE_HOLD.map((w) => (
              <div key={w.who} className="card p-4">
                <dt className="font-semibold">{w.who}</dt>
                <dd className="mt-1 text-sm text-ink-2">{w.data}</dd>
              </div>
            ))}
          </dl>
          <p className="text-sm text-ink-2">
            Location is read once, when a cleaner checks in, takes a photo or finishes a visit. Duly does not track anyone in the background. The screens an Enterprise or a client sees show which vendor, which site and what
            happened; they do not show cleaners&apos; names, pay or prices.
          </p>
        </section>

        <section className="space-y-3" aria-labelledby="who">
          <h2 id="who" className="text-2xl">
            Who else handles it for us
          </h2>
          <dl className="space-y-3">
            {WHERE_IT_GOES.map((w) => (
              <div key={w.who} className="card p-4">
                <dt className="font-semibold">{w.who}</dt>
                <dd className="mt-1 text-sm text-ink-2">{w.what}</dd>
              </div>
            ))}
          </dl>
        </section>

        <section className="space-y-3" aria-labelledby="long">
          <h2 id="long" className="text-2xl">
            How long we keep it
          </h2>
          <dl className="space-y-3">
            {HOW_LONG.map((w) => (
              <div key={w.data} className="card p-4">
                <dt className="font-semibold">{w.data}</dt>
                <dd className="mt-1 text-sm text-ink-2">{w.period}</dd>
              </div>
            ))}
          </dl>
        </section>

        <section className="space-y-3" aria-labelledby="rights">
          <h2 id="rights" className="text-2xl">
            What you can do
          </h2>
          <ul className="list-disc space-y-2 pl-5 text-ink-2">
            {YOUR_RIGHTS.map((r) => (
              <li key={r}>{r}</li>
            ))}
          </ul>
          <p>
            <Link to="/account" className="link-action font-semibold text-primary">
              Go to your account
            </Link>
          </p>
        </section>

        <section className="space-y-2" aria-labelledby="contact">
          <h2 id="contact" className="text-2xl">
            Questions
          </h2>
          {contact ? (
            <p className="text-ink-2">
              Write to{' '}
              <a href={`mailto:${contact}`} className="font-semibold text-primary underline">
                {contact}
              </a>
              .
            </p>
          ) : (
            <p className="text-ink-2">Ask your organisation&apos;s administrator, or use the tools on your Account page. A contact address for privacy questions will be added here before this notice is final.</p>
          )}
        </section>
      </article>
    </AppShell>
  )
}
