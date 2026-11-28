// The standing rota and its CSV import. Pure, so it can be tested. The database decides who may do what and checks every row of an import
// (`import_rota`); this reads the file a person chose, turns it into rows, and says what is wrong with the file before anything is sent.

export const WEEKDAYS = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'] as const
export type Weekday = (typeof WEEKDAYS)[number]
export const WEEKDAY_LABEL: Record<Weekday, string> = { mon: 'Monday', tue: 'Tuesday', wed: 'Wednesday', thu: 'Thursday', fri: 'Friday', sat: 'Saturday', sun: 'Sunday' }

export const MAX_IMPORT_ROWS = 500
export const MAX_IMPORT_BYTES = 256 * 1024

export type ImportRow = { line: number; site: string; weekday: string; email: string; role: string }

/** Split CSV text into rows of cells: quotes, doubled quotes, commas or semicolons or tabs, and CRLF or LF. A leading byte-order mark is dropped. */
export function parseCsv(text: string): string[][] {
  const src = text.charCodeAt(0) === 0xfeff ? text.slice(1) : text
  const first = src.split(/\r?\n/, 1)[0] ?? ''
  const delimiter = [',', ';', '\t'].map((d) => [d, first.split(d).length] as const).sort((a, b) => b[1] - a[1])[0]![0]
  const rows: string[][] = []
  let row: string[] = []
  let cell = ''
  let quoted = false
  for (let i = 0; i < src.length; i++) {
    const ch = src[i]!
    if (quoted) {
      if (ch === '"') {
        if (src[i + 1] === '"') {
          cell += '"'
          i++
        } else quoted = false
      } else cell += ch
    } else if (ch === '"' && cell === '') quoted = true
    else if (ch === delimiter) {
      row.push(cell)
      cell = ''
    } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && src[i + 1] === '\n') i++
      row.push(cell)
      rows.push(row)
      row = []
      cell = ''
    } else cell += ch
  }
  if (cell !== '' || row.length > 0) {
    row.push(cell)
    rows.push(row)
  }
  return rows
}

const HEADER_ALIASES: Record<string, 'site' | 'weekday' | 'email' | 'role'> = {
  site: 'site', 'site name': 'site', location: 'site',
  weekday: 'weekday', day: 'weekday', 'day of week': 'weekday',
  email: 'email', 'e-mail': 'email', 'email address': 'email', cleaner: 'email',
  role: 'role',
}

/** The rows of a rota file, with the line each came from (the header is line 1), or a plain reason the file cannot be used. */
export function rotaRowsFromCsv(text: string): { rows: ImportRow[]; problem: string | null } {
  if (new TextEncoder().encode(text).length > MAX_IMPORT_BYTES) return { rows: [], problem: 'That file is too big for a rota. Split it and import it in parts.' }
  const table = parseCsv(text)
  if (table.length === 0) return { rows: [], problem: 'That file is empty.' }
  const head = table[0]!.map((h) => HEADER_ALIASES[h.trim().toLowerCase()])
  const at = (k: 'site' | 'weekday' | 'email' | 'role') => head.indexOf(k)
  const missing = (['site', 'weekday', 'email'] as const).filter((k) => at(k) < 0)
  if (missing.length > 0) return { rows: [], problem: `The first line must name the columns. Missing: ${missing.join(', ')}. Use site, weekday, email and (optionally) role.` }
  const rows: ImportRow[] = []
  table.slice(1).forEach((cells, i) => {
    if (cells.every((c) => c.trim() === '')) return
    const get = (k: 'site' | 'weekday' | 'email' | 'role') => (at(k) < 0 ? '' : (cells[at(k)] ?? '').trim())
    rows.push({ line: i + 2, site: get('site'), weekday: get('weekday'), email: get('email'), role: get('role') })
  })
  if (rows.length === 0) return { rows: [], problem: 'The file has the column names but no rows.' }
  if (rows.length > MAX_IMPORT_ROWS) return { rows: [], problem: `That file has ${rows.length} rows. Import at most ${MAX_IMPORT_ROWS} at a time.` }
  return { rows, problem: null }
}

/** An example file to download, so the columns are never guessed. */
export function rotaTemplate(): string {
  return ['site,weekday,email,role', 'Gym Colchester,Monday,cleaner@example.com,lead', 'Gym Colchester,Tuesday,cleaner@example.com,crew', ''].join('\r\n')
}

/** Group rota slots by weekday for the grid, keeping the order the database gave them. */
export function slotsByDay<T extends { weekday: string }>(slots: T[]): Record<Weekday, T[]> {
  const out = Object.fromEntries(WEEKDAYS.map((d) => [d, [] as T[]])) as Record<Weekday, T[]>
  for (const s of slots) if ((WEEKDAYS as readonly string[]).includes(s.weekday)) out[s.weekday as Weekday].push(s)
  return out
}

/** What rolling means, in words. */
export function rollingText(weeks: number): string {
  return weeks <= 0 ? 'Not rolling: visits are only booked when someone books them.' : `Rolling: kept booked ${weeks} week${weeks === 1 ? '' : 's'} ahead, topped up every night.`
}

/** A reason leave cannot be saved, or null. The database checks again. */
export function leaveProblem(from: string, to: string): string | null {
  if (!from || !to) return 'Choose the first and last day of the leave.'
  if (to < from) return 'The last day cannot be before the first.'
  const days = (Date.parse(`${to}T00:00:00Z`) - Date.parse(`${from}T00:00:00Z`)) / 86400000
  if (days > 365) return 'Leave can be at most a year at a time.'
  return null
}

const fmt = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString('en-GB', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' })

/** "Mon 7 Dec" for one day, "Mon 7 Dec to Fri 11 Dec" for a run. */
export function leaveText(from: string, to: string): string {
  return from === to ? fmt(from) : `${fmt(from)} to ${fmt(to)}`
}

/** What adding leave did to the visits, in words. */
export function leaveResultText(visits: number): string {
  return visits === 0 ? 'Leave saved. No visits needed changing.' : `Leave saved. ${visits} visit${visits === 1 ? '' : 's'} now ${visits === 1 ? 'needs' : 'need'} a cleaner: see Dispatch.`
}

/** The weekdays left once one is switched on or off, in week order. */
export function toggleDay(days: string[], day: Weekday): Weekday[] {
  const next = new Set(days)
  if (next.has(day)) next.delete(day)
  else next.add(day)
  return WEEKDAYS.filter((d) => next.has(d))
}
