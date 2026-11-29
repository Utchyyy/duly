import { Link, useRouter } from '@tanstack/react-router'
import type { ReactNode } from 'react'

/**
 * "Back" for a page reached from several places (a visit is opened from Delivery, Dispatch, Jobs, the inbox and the client's site view): it goes
 * back to where the person came from. If there is nothing to go back to (a link from an email, a refresh in a new tab) it goes to `fallback`.
 * It is a real link, so it still works with the keyboard and when opened in a new tab.
 */
export function BackLink({ fallback, className = 'link-action text-sm font-medium text-primary', children = '← Back' }: { fallback: string; className?: string; children?: ReactNode }) {
  const router = useRouter()
  return (
    <Link
      to={fallback}
      className={className}
      onClick={(e) => {
        if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return
        if (router.history.canGoBack()) {
          e.preventDefault()
          router.history.back()
        }
      }}
    >
      {children}
    </Link>
  )
}
