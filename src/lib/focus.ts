// Rules and wording for focus tasks (one-off jobs raised outside a site's routine work schedule). Pure, so it can be tested.
// The database decides who may raise, photograph and finish one (`raise_focus_task`, `set_focus_photo`, `complete_focus_task`); this only
// helps the screens say the right thing and build file names the database will accept.
import { safeFileName } from './claimEvidence.ts'

export type FocusStatus = 'open' | 'done' | 'cancelled'
export type FocusSide = 'vendor' | 'enterprise' | 'duly'
export type FocusPhotoKind = 'pre' | 'post'

export const SIDE_LABEL: Record<FocusSide, string> = { vendor: 'Raised by the vendor', enterprise: 'Raised by the Enterprise', duly: 'Raised by Duly' }

/** Where a task's photo goes: <task id>/<pre|post>-<time>-<name>. The database insists on this shape. */
export function focusPhotoPath(taskId: string, kind: FocusPhotoKind, fileName: string, at = Date.now()): string {
  return `${taskId}/${kind}-${at}-${safeFileName(fileName)}`
}

/** A reason a photo cannot be used, or null. Photos only (the bucket allows JPG, PNG, WebP, HEIC up to 10 MB). */
export function checkFocusPhoto(file: { name: string; size: number; type: string }): string | null {
  if (file.size <= 0) return 'That photo is empty.'
  if (file.size > 10 * 1024 * 1024) return 'That photo is over 10 MB.'
  const ext = (file.name.split('.').pop() ?? '').toLowerCase()
  const type = file.type || ({ jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp', heic: 'image/heic' } as Record<string, string>)[ext] || ''
  if (!['image/jpeg', 'image/png', 'image/webp', 'image/heic'].includes(type)) return 'Take or choose a photo (JPG, PNG, WebP or HEIC).'
  return null
}

/** Past its time and still open. A task with no time is never overdue. */
export function isOverdue(task: { status: string; due_by: string | null }, now = Date.now()): boolean {
  return task.status === 'open' && task.due_by != null && new Date(task.due_by).getTime() < now
}

/** What the crew need before they can finish: the after photo. */
export function finishProblem(task: { post_path: string | null }): string | null {
  return task.post_path ? null : 'Take the after photo first.'
}

/** How long a task has been overdue, in plain words. The database works out the hours. */
export function overdueText(hours: number): string {
  if (hours < 1) return 'Overdue by less than an hour'
  if (hours < 48) return `Overdue by ${hours} hour${hours === 1 ? '' : 's'}`
  return `Overdue by ${Math.floor(hours / 24)} days`
}
