import { Link } from '@tanstack/react-router'
import { Badge, ErrorNote } from '#/components/ui'
import { must, useLoad, when } from '#/lib/format'
import { overdueText } from '#/lib/focus'
import { supabase } from '#/lib/supabase'

/** Focus tasks past their time, longest overdue first (worked out in SQL). Shows nothing when there are none. */
export function OverdueFocus({ vendorId, enterpriseId, to }: { vendorId?: string; enterpriseId?: string; to: '/pro/focus' | '/enterprise/focus' }) {
  const { data, error } = useLoad(
    async () => must(await supabase().rpc('overdue_focus_tasks', vendorId ? { p_vendor: vendorId } : { p_enterprise: enterpriseId })),
    [vendorId, enterpriseId],
  )
  if (error) return <ErrorNote message={error} />
  if (!data || data.length === 0) return null
  return (
    <section className="space-y-2" aria-label="Overdue focus tasks">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-xl">Overdue focus tasks ({data.length})</h2>
        <Link to={to} className="link-action text-sm font-semibold text-primary">
          Open Focus tasks
        </Link>
      </div>
      {data.map((t) => (
        <div key={t.task_id} className="card flex flex-wrap items-start justify-between gap-2 border-alert p-4">
          <div>
            <p className="font-semibold">{t.body}</p>
            <p className="text-sm text-ink-2">
              {[t.area_name, t.site_name, enterpriseId ? t.vendor_name : null].filter(Boolean).join(' · ')} · was due {when(t.due_by)}
            </p>
          </div>
          <Badge value="not_met">{overdueText(t.hours_overdue)}</Badge>
        </div>
      ))}
    </section>
  )
}
