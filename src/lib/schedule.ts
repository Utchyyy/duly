import type { Json } from './database.types'

export type Standard = { id: string; text: string }
export type Area = {
  id: string
  name: string
  area_type?: string
  minutes: number
  standards: Standard[]
}
export type Section = { name: string; areas: Area[] }
export type Schedule = Section[]

export function parseSchedule(json: Json | null | undefined): Schedule {
  if (!Array.isArray(json)) return []
  return json.map((s) => {
    const sec = (s ?? {}) as Record<string, unknown>
    const areas = Array.isArray(sec.areas)
      ? (sec.areas as Record<string, unknown>[])
      : []
    return {
      name: String(sec.name ?? 'Section'),
      areas: areas.map((a) => ({
        id: String(a.id ?? newId()),
        name: String(a.name ?? 'Area'),
        area_type: typeof a.area_type === 'string' ? a.area_type : undefined,
        minutes: Number(a.minutes ?? 0),
        standards: Array.isArray(a.standards)
          ? (a.standards as Record<string, unknown>[]).map((st) => ({
              id: String(st.id),
              text: String(st.text),
            }))
          : [],
      })),
    }
  })
}

export function totalMinutes(schedule: Schedule): number {
  return schedule.reduce(
    (sum, s) =>
      sum +
      s.areas.reduce(
        (m, a) => m + (Number.isFinite(a.minutes) ? a.minutes : 0),
        0,
      ),
    0,
  )
}

export function newId(): string {
  return Math.random().toString(36).slice(2, 10)
}

export type LibraryStandard = {
  id: string
  segment: string
  area_type: string
  text: string
}

/** Copy a template into a brief, attaching standards from the library for the buyer's segment. */
export function fromTemplate(
  templateSections: Json,
  library: LibraryStandard[],
  segment: string,
): Schedule {
  const base = parseSchedule(templateSections)
  const pick = (areaType?: string) => {
    if (!areaType) return []
    const own = library.filter(
      (l) => l.area_type === areaType && l.segment === segment,
    )
    const any = own.length
      ? own
      : library.filter((l) => l.area_type === areaType)
    return any.map((l) => ({ id: l.id, text: l.text }))
  }
  return base.map((s) => ({
    ...s,
    areas: s.areas.map((a) => ({
      ...a,
      id: `${a.id}-${newId()}`,
      standards: a.standards.length ? a.standards : pick(a.area_type),
    })),
  }))
}

export function hoursLabel(minutes: number): string {
  const h = Math.floor(minutes / 60)
  const m = Math.round(minutes % 60)
  return h ? `${h}h${m ? ` ${m}m` : ''}` : `${m}m`
}

/** Minutes between two "HH:MM" clock times; an end at or before the start runs past midnight. Null if either is missing or they are equal. */
export function windowMinutes(
  start: string | null | undefined,
  end: string | null | undefined,
): number | null {
  const toMin = (t: string | null | undefined) => {
    const m = /^(\d{1,2}):(\d{2})/.exec(t ?? '')
    return m ? Number(m[1]) * 60 + Number(m[2]) : null
  }
  const a = toMin(start)
  const b = toMin(end)
  if (a === null || b === null || a === b) return null
  return b > a ? b - a : b + 1440 - a
}

const DAY_CODES = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat']

/** What the "first clean" box starts as, "YYYY-MM-DDTHH:MM" in the person's own time: the next of the brief's visit days (from tomorrow) at the brief's start time, else tomorrow at 09:00. */
export function firstCleanDefault(days: string[] | null | undefined, start: string | null | undefined, now: Date = new Date()): string {
  const m = /^(\d{1,2}):(\d{2})/.exec(start ?? '')
  const time = m ? `${m[1]!.padStart(2, '0')}:${m[2]}` : '09:00'
  const d = new Date(now)
  d.setDate(d.getDate() + 1)
  if (days && days.length > 0) {
    for (let i = 0; i < 7 && !days.includes(DAY_CODES[d.getDay()]!); i++) d.setDate(d.getDate() + 1)
  }
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${time}`
}

/** The areas of a timed schedule as plain lines for a summary: "Section: Area (standard; standard)". No minutes. Mirrors private.schedule_summary in the database. */
export function scheduleSummary(schedule: Schedule): string {
  const lines: string[] = []
  for (const sec of schedule) {
    for (const a of sec.areas) {
      const standards = a.standards.map((st) => st.text.trim()).filter(Boolean)
      lines.push(`${sec.name.trim() || 'Areas'}: ${a.name.trim() || 'Area'}${standards.length ? ` (${standards.join('; ')})` : ''}`)
    }
  }
  return lines.join('\n').slice(0, 4000)
}
