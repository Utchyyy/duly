import { Link, createFileRoute } from '@tanstack/react-router'
import { useState } from 'react'
import { Empty } from '#/components/Shells'
import { Badge, ErrorNote, Loading, Section } from '#/components/ui'
import { scoreText } from '#/lib/audit'
import { must, useLoad, when } from '#/lib/format'
import { rangeDates } from '#/lib/measures'
import type { RangeKey } from '#/lib/measures'
import { supabase } from '#/lib/supabase'
import { useEnterprise } from '#/lib/useEnterprise'

export const Route = createFileRoute('/enterprise/quality')({ component: EnterpriseQuality })

function EnterpriseQuality() {
  const ent = useEnterprise()!
  const [range, setRange] = useState<RangeKey>('30')
  const { data, error } = useLoad(async () => {
    const { from, to } = rangeDates(Number(range))
    return must(await supabase().rpc('enterprise_quality_audits', { p_enterprise: ent.id, p_from: from, p_to: to }))
  }, [ent.id, range])

  if (error) return <ErrorNote message={error} />
  if (!data) return <Loading />
  const scored = data.filter((a) => a.score != null)
  const average = scored.length ? scored.reduce((n, a) => n + Number(a.score), 0) / scored.length : null
  const vendors = Array.from(new Set(data.map((a) => a.vendor_org_id)))

  return (
    <div className="space-y-8">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 className="text-3xl">Quality audits</h1>
          <p className="mt-1 max-w-2xl text-sm text-ink-2">
            Inspections your vendors' supervisors record on finished visits, lowest score first. You see the score and the areas that failed.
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
          <p className="mt-1 font-display text-3xl">{data.length}</p>
        </div>
        <div className="card p-4">
          <p className="text-sm text-ink-2">Vendors audited</p>
          <p className="mt-1 font-display text-3xl">{vendors.length}</p>
        </div>
      </div>
      <Section title="Audits">
        {data.length === 0 ? (
          <Empty title="No audits in this period">When a vendor audits a finished visit, it appears here.</Empty>
        ) : (
          <div className="space-y-2">
            {data.map((a) => (
              <div key={a.audit_id} className="card flex flex-wrap items-start justify-between gap-3 p-4">
                <div>
                  <p className="font-semibold">
                    {a.vendor_name} · {a.site_name}
                  </p>
                  <p className="text-sm text-ink-2">Visit {when(a.scheduled_start)}</p>
                  {a.failed_areas.length > 0 && <p className="mt-1 text-sm text-alert">Failed: {a.failed_areas.join(', ')}</p>}
                </div>
                <div className="flex items-center gap-3">
                  <Badge value={a.failed_areas.length === 0 ? 'met' : 'not_met'}>{scoreText(a.score)}</Badge>
                  <Link to="/jobs/$jobId" params={{ jobId: a.job_id }} className="link-action text-sm font-semibold text-primary">
                    Visit
                  </Link>
                </div>
              </div>
            ))}
          </div>
        )}
      </Section>
    </div>
  )
}
