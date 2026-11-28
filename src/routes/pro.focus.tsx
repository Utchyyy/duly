import { createFileRoute } from '@tanstack/react-router'
import { FocusTasks } from '#/components/FocusTasks'
import { useVendor } from '#/lib/vendor'

export const Route = createFileRoute('/pro/focus')({ component: ProFocus })

function ProFocus() {
  const vendor = useVendor()!
  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-3xl">Focus tasks</h1>
        <p className="mt-1 max-w-2xl text-sm text-ink-2">
          One-off jobs outside the routine work schedule: raise them yourself, or see what your Enterprise has asked for. Your crew do them from the job sheet with a before and an
          after photo, and each one stays here as a dated record.
        </p>
      </div>
      <FocusTasks mode="vendor" scope={{ vendorId: vendor.id }} />
    </div>
  )
}
