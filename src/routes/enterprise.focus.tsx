import { createFileRoute } from '@tanstack/react-router'
import { FocusTasks } from '#/components/FocusTasks'

export const Route = createFileRoute('/enterprise/focus')({ component: EnterpriseFocus })

function EnterpriseFocus() {
  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-3xl">Focus tasks</h1>
        <p className="mt-1 max-w-2xl text-sm text-ink-2">
          Ask a vendor for a one-off job outside the routine schedule. When their crew finish it you see the before and after photos here, and the task stays as a dated
          record.
        </p>
      </div>
      <FocusTasks mode="enterprise" />
    </div>
  )
}
