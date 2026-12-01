import { createFileRoute } from '@tanstack/react-router'
import { TeamManager } from '#/components/TeamManager'
import { useVendor } from '#/lib/vendor'

export const Route = createFileRoute('/pro/team')({ component: ProTeam })

function ProTeam() {
  const vendor = useVendor()!
  return (
    <div className="space-y-6">
      <h1 className="text-3xl">Team</h1>
      <TeamManager
        orgId={vendor.id}
        roles={['operative', 'dispatcher', 'vendor_admin']}
        canAdd={vendor.isAdmin}
        hint="Add them by email. They do not need an account yet: they join your team when they first sign in with that email (cleaners at Duly Crew, /crew). Then assign them to jobs."
      />
    </div>
  )
}
