// How the crew's checklist is organised on the phone: sections that hold tasks (the sub-sections of the work schedule),
// each task holding cleaning areas. A task is complete only when every area is ticked AND it has an after photo.
// Pure, so the rules are tested; the database enforces the same rules when the visit is finished.

export type TaskState = 'done' | 'needs_photo' | 'in_progress' | 'todo'

export function taskState(areasDone: number, areas: number, afterPhotos: number): TaskState {
  if (areas > 0 && areasDone >= areas) return afterPhotos > 0 ? 'done' : 'needs_photo'
  return areasDone > 0 || afterPhotos > 0 ? 'in_progress' : 'todo'
}

export type TaskLike = { section: string; id: string; name: string; state: TaskState }
export type SectionBlock<T extends TaskLike> = { section: string; tasks: T[]; done: number; complete: boolean }

/** Tasks grouped by section in the order the schedule gives them. */
export function bySection<T extends TaskLike>(tasks: T[]): SectionBlock<T>[] {
  const out: SectionBlock<T>[] = []
  for (const t of tasks) {
    let block = out.find((b) => b.section === t.section)
    if (!block) {
      block = { section: t.section, tasks: [], done: 0, complete: false }
      out.push(block)
    }
    block.tasks.push(t)
  }
  for (const b of out) {
    b.done = b.tasks.filter((t) => t.state === 'done').length
    b.complete = b.tasks.length > 0 && b.done === b.tasks.length
  }
  return out
}

/** What is still to do, in schedule order, with what each needs. */
export function remaining<T extends TaskLike>(tasks: T[]): { task: T; needs: string }[] {
  return tasks
    .filter((t) => t.state !== 'done')
    .map((task) => ({
      task,
      needs: task.state === 'needs_photo' ? 'Take an after photo' : task.state === 'in_progress' ? 'Tick the rest and take an after photo' : 'Not started',
    }))
}

// Why an area was skipped. The codes match the database; the words are what the crew see.
export const SKIP_CODES = [
  { code: 'next_visit', label: 'Do it on the next visit' },
  { code: 'not_accessible', label: 'Closed or not accessible' },
  { code: 'equipment_fault', label: 'Equipment or fitting out of order' },
  { code: 'not_needed', label: 'Already clean, not needed' },
  { code: 'out_of_time', label: 'Ran out of time' },
  { code: 'safety', label: 'Not safe to do now' },
  { code: 'supplies', label: 'Missing supplies or equipment' },
  { code: 'other', label: 'Something else' },
] as const
export type SkipCode = (typeof SKIP_CODES)[number]['code']

export const skipLabel = (code: string | null | undefined): string => SKIP_CODES.find((c) => c.code === code)?.label ?? 'Not recorded'

/**
 * A reason read from what the crew typed, so the code can be pre-selected and the note used for planning.
 * Plain keyword rules: the person always sees, and can change, the code before sending.
 */
export function suggestSkipCode(text: string): SkipCode | null {
  const t = text.toLowerCase()
  if (!t.trim()) return null
  const rules: [SkipCode, RegExp][] = [
    ['safety', /unsafe|hazard|danger|slippery|wet floor|spill|sharp|needle|chemical spill|biohazard/],
    ['equipment_fault', /broken|out of order|not working|fault|leak|blocked|flood|jammed/],
    ['supplies', /no (stock|chemical|supplies|bags|cloths|paper)|ran out of (chemical|stock|supplies|bags)|missing (equipment|hoover|mop|bucket)|out of stock/],
    ['not_accessible', /closed|locked|no access|inaccessible|in use|class|event|occupied|members? (are|were) (using|in)|busy/],
    ['next_visit', /tomorrow|next (visit|time)|another day|later|postpone|move (it |this )?to|carry (it )?over/],
    ['out_of_time', /no time|out of time|running late|ran out of time|short of time|not enough time/],
    ['not_needed', /already (clean|done)|clean enough|spotless|not needed|no need|nothing to (do|clean)/],
  ]
  for (const [code, rx] of rules) if (rx.test(t)) return code
  return null
}

// Which sections and tasks the person has open, kept for the visit in this browser tab (a phone can drop the page while the camera is open).
const openKey = (jobId: string) => `duly-crew-open-${jobId}`
export function readOpen(jobId: string): Record<string, boolean> {
  try {
    const raw = typeof sessionStorage === 'undefined' ? null : sessionStorage.getItem(openKey(jobId))
    const v: unknown = raw ? JSON.parse(raw) : {}
    return v && typeof v === 'object' && !Array.isArray(v) ? (v as Record<string, boolean>) : {}
  } catch {
    return {}
  }
}
export function writeOpen(jobId: string, state: Record<string, boolean>): void {
  try {
    if (typeof sessionStorage !== 'undefined') sessionStorage.setItem(openKey(jobId), JSON.stringify(state))
  } catch {
    // storage can be blocked; the sheet works without it
  }
}
