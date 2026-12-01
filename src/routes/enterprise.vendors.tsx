import { createFileRoute } from '@tanstack/react-router'
import { useState } from 'react'
import { Empty } from '#/components/Shells'
import { Badge, ErrorNote, Loading, Section, Table } from '#/components/ui'
import { day, must, useLoad } from '#/lib/format'
import { supabase } from '#/lib/supabase'
import { VendorCompliance } from '#/components/VendorCompliance'
import { useEnterprise } from '#/lib/useEnterprise'

export const Route = createFileRoute('/enterprise/vendors')({
  component: EnterpriseVendors,
})

function EnterpriseVendors() {
  const enterprise = useEnterprise()!
  const [busy, setBusy] = useState<string | null>(null)
  const [actionError, setActionError] = useState<string | null>(null)
  const { data, error, reload } = useLoad(async () => {
    const db = supabase()
    const [roster, required, compliance, directory] = await Promise.all([
      db
        .from('enterprise_vendors')
        .select(
          'vendor_org_id, status, note, created_at, status_changed_at, vendor:organisations!enterprise_vendors_vendor_org_id_fkey(name)',
        )
        .eq('enterprise_org_id', enterprise.id)
        .order('created_at'),
      db
        .from('enterprise_requirements')
        .select('kind')
        .eq('enterprise_org_id', enterprise.id)
        .order('kind'),
      db.rpc('enterprise_vendor_compliance', { p_enterprise: enterprise.id }),
      db.rpc('enterprise_vendor_directory', { p_enterprise: enterprise.id }),
    ])
    return {
      roster: must(roster),
      required: must(required).map((r) => r.kind as string),
      compliance: must(compliance),
      directory: must(directory),
    }
  }, [enterprise.id])

  async function setStatus(vendorId: string, status: 'active' | 'suspended') {
    setBusy(vendorId)
    setActionError(null)
    const { error: err } = await supabase().rpc(
      'enterprise_set_vendor_status',
      { p_enterprise: enterprise.id, p_vendor: vendorId, p_status: status },
    )
    setBusy(null)
    if (err) return setActionError(err.message)
    reload()
  }

  async function join(vendorId: string) {
    setBusy(vendorId)
    setActionError(null)
    const { error: err } = await supabase().rpc('enterprise_join_vendor', {
      p_enterprise: enterprise.id,
      p_vendor: vendorId,
    })
    setBusy(null)
    if (err) return setActionError(err.message)
    reload()
  }

  if (error) return <ErrorNote message={error} />
  if (!data) return <Loading />

  return (
    <div className="space-y-8">
      <div>
        <h1 className="text-3xl">Vendors</h1>
        <p className="mt-1 max-w-2xl text-sm text-ink-2">
          Duly onboards vendors; the directory below lists every vendor it has
          onboarded. Open their company documents and accept or reject each one
          as your own second check, then add the vendor to your roster. Only
          vendors on your roster can be appointed to your sites. Suspending a
          vendor stops new appointments and new quotes being accepted. Visits
          already booked carry on.
        </p>
      </div>
      <ErrorNote message={actionError} />
      <Section title="Vendors onboarded by Duly">
        {data.directory.length === 0 ? (
          <Empty title="No onboarded vendors yet">
            Vendors appear here once Duly has finished onboarding them.
          </Empty>
        ) : (
          <Table
            head={['Vendor', 'Onboarded', 'Duly checks', 'Your roster', '']}
          >
            {data.directory.map((d) => (
              <tr key={d.vendor_org_id}>
                <td className="font-semibold">{d.vendor_name}</td>
                <td>{day(d.onboarded_at)}</td>
                <td className="text-ink-2">
                  {d.duly_verified_claims} of {d.company_claims} company{' '}
                  {d.company_claims === 1 ? 'claim' : 'claims'} verified
                </td>
                <td>
                  {d.roster_status ? (
                    <Badge value={d.roster_status} />
                  ) : (
                    <span className="text-ink-2">Not on your roster</span>
                  )}
                </td>
                <td className="text-right">
                  {enterprise.canManage &&
                    (d.roster_status === null ||
                      d.roster_status === 'invited') && (
                      <button
                        className="btn btn-primary text-sm"
                        disabled={busy === d.vendor_org_id}
                        onClick={() => void join(d.vendor_org_id)}
                      >
                        Add to my roster
                      </button>
                    )}
                </td>
              </tr>
            ))}
          </Table>
        )}
      </Section>
      <Section title="Your roster">
        {data.roster.length === 0 ? (
          <Empty title="No vendors on your roster yet">
            Add one from the list above.
          </Empty>
        ) : (
          <Table head={['Vendor', 'Status', 'Note', 'Added', '']}>
            {data.roster.map((r) => (
              <tr key={r.vendor_org_id}>
                <td className="font-semibold">{r.vendor?.name}</td>
                <td>
                  <Badge value={r.status} />
                </td>
                <td className="text-ink-2">{r.note ?? ''}</td>
                <td>{day(r.created_at)}</td>
                <td className="text-right">
                  {enterprise.canManage &&
                    (r.status === 'active' ? (
                      <button
                        className="btn btn-ghost text-sm"
                        disabled={busy === r.vendor_org_id}
                        onClick={() =>
                          void setStatus(r.vendor_org_id, 'suspended')
                        }
                      >
                        Suspend
                      </button>
                    ) : (
                      <button
                        className="btn btn-primary text-sm"
                        disabled={busy === r.vendor_org_id}
                        onClick={() =>
                          void setStatus(r.vendor_org_id, 'active')
                        }
                      >
                        {r.status === 'invited'
                          ? 'Accept onto roster'
                          : 'Make active again'}
                      </button>
                    ))}
                </td>
              </tr>
            ))}
          </Table>
        )}
      </Section>
      <VendorCompliance
        enterpriseId={enterprise.id}
        canManage={enterprise.canManage}
        required={data.required}
        rows={data.compliance}
        onChange={reload}
      />
    </div>
  )
}
