import { useNavigate } from '@tanstack/react-router'
import { useVendorChoices } from '#/lib/vendor'

/**
 * For a person who works for more than one company in Pro: which company the console is showing. Hidden for everyone else. Quotes, schedules and visits
 * belong to one company, so changing it goes back to Today rather than leaving a page that now belongs to the other.
 */
export function VendorSwitcher() {
  const { choices, current, select } = useVendorChoices()
  const navigate = useNavigate()
  if (choices.length < 2 || !current) return null
  return (
    <label className="mt-3 block text-xs text-pro-ink/70">
      Company
      <select
        className="field mt-1 w-full text-ink"
        value={current.id}
        onChange={(e) => {
          select(e.target.value)
          void navigate({ to: '/pro' })
        }}
      >
        {choices.map((c) => (
          <option key={c.id} value={c.id}>
            {c.name}
          </option>
        ))}
      </select>
    </label>
  )
}
