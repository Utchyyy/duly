import { useCallback, useSyncExternalStore } from 'react'
import { useAuth } from './auth'
import { pickVendor, vendorChoices } from './vendorChoice.ts'
import type { VendorOrg } from './vendorChoice.ts'

export type { VendorOrg }

// The person's choice is remembered in this browser only; it is a convenience, never a permission (what they may see still comes from their memberships).
const KEY = 'duly:vendor'
const CHANGED = 'duly:vendor-changed'

function read(): string | null {
  try {
    return localStorage.getItem(KEY)
  } catch {
    return null
  }
}

function subscribe(onChange: () => void): () => void {
  window.addEventListener(CHANGED, onChange)
  window.addEventListener('storage', onChange)
  return () => {
    window.removeEventListener(CHANGED, onChange)
    window.removeEventListener('storage', onChange)
  }
}

/** The vendor organisation the signed-in person is working as in Pro (their choice, else the first). */
export function useVendor(): VendorOrg | null {
  const { memberships } = useAuth()
  const preferred = useSyncExternalStore(subscribe, read, () => null)
  return pickVendor(memberships, preferred)
}

/** Every company the person works for, which one is showing, and a way to change it. */
export function useVendorChoices(): { choices: VendorOrg[]; current: VendorOrg | null; select: (id: string) => void } {
  const { memberships } = useAuth()
  const preferred = useSyncExternalStore(subscribe, read, () => null)
  const select = useCallback((id: string) => {
    try {
      localStorage.setItem(KEY, id)
    } catch {
      /* private window or blocked storage: the choice just lasts until the page reloads */
    }
    window.dispatchEvent(new Event(CHANGED))
  }, [])
  return { choices: vendorChoices(memberships), current: pickVendor(memberships, preferred), select }
}
