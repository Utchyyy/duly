// Which company Pro is showing for a person who works for one or more vendors. Pure, so it can be tested.

export type MembershipLike = { org_id: string; role: string; org: { id: string; name: string; kind: string } | null }

export type VendorOrg = { id: string; name: string; isAdmin: boolean }

/** The companies a person works for in Pro: every vendor organisation they are an admin or dispatcher of, once each, in the order they joined. Pure. */
export function vendorChoices(memberships: MembershipLike[]): VendorOrg[] {
  const out: VendorOrg[] = []
  for (const m of memberships) {
    if (m.org?.kind !== 'vendor' || (m.role !== 'vendor_admin' && m.role !== 'dispatcher')) continue
    const seen = out.find((o) => o.id === m.org!.id)
    if (seen) seen.isAdmin = seen.isAdmin || m.role === 'vendor_admin'
    else out.push({ id: m.org.id, name: m.org.name, isAdmin: m.role === 'vendor_admin' })
  }
  return out
}

/** The company Pro is showing: the one the person chose if they still work for it, otherwise the first. Pure. */
export function pickVendor(memberships: MembershipLike[], preferredId: string | null): VendorOrg | null {
  const all = vendorChoices(memberships)
  return all.find((o) => o.id === preferredId) ?? all[0] ?? null
}

