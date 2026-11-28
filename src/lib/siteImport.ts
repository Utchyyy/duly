// Reading a file of sites for `import_sites`. Pure, so it can be tested. The database checks every row again and decides; this reads the file,
// says what is wrong with the file itself, and gets the rows ready (including each postcode's place, looked up separately).
import { parseCsv } from './rota.ts'

export const MAX_SITE_ROWS = 200
export const MAX_SITE_BYTES = 256 * 1024

export type SiteRow = { line: number; name: string; address_line1: string; town: string; postcode: string; access_notes: string; geofence_m: string }
export type PlacedRow = SiteRow & { lat: number | null; lng: number | null }
export type Place = { lat: number; lng: number; town: string }

type Col = 'name' | 'address_line1' | 'town' | 'postcode' | 'access_notes' | 'geofence_m'
const ALIASES: Record<string, Col> = {
  name: 'name', site: 'name', 'site name': 'name',
  address: 'address_line1', 'address line 1': 'address_line1', address_line1: 'address_line1', street: 'address_line1',
  town: 'town', city: 'town',
  postcode: 'postcode', 'post code': 'postcode', 'postal code': 'postcode',
  'access notes': 'access_notes', access: 'access_notes', notes: 'access_notes',
  'on-site distance': 'geofence_m', 'on site distance': 'geofence_m', geofence: 'geofence_m', 'geofence (m)': 'geofence_m', distance: 'geofence_m',
}

/** The rows of a sites file, with the line each came from (the header is line 1), or a plain reason the file cannot be used. */
export function siteRowsFromCsv(text: string): { rows: SiteRow[]; problem: string | null } {
  if (new TextEncoder().encode(text).length > MAX_SITE_BYTES) return { rows: [], problem: 'That file is too big. Split it and import it in parts.' }
  const table = parseCsv(text)
  if (table.length === 0) return { rows: [], problem: 'That file is empty.' }
  const head = table[0]!.map((h) => ALIASES[h.trim().toLowerCase()])
  const at = (c: Col) => head.indexOf(c)
  const missing = (['name', 'postcode'] as const).filter((c) => at(c) < 0)
  if (missing.length > 0) return { rows: [], problem: `The first line must name the columns. Missing: ${missing.join(', ')}. Use name and postcode, and optionally address, town, access notes and on-site distance.` }
  const rows: SiteRow[] = []
  table.slice(1).forEach((cells, i) => {
    if (cells.every((c) => c.trim() === '')) return
    const get = (c: Col) => (at(c) < 0 ? '' : (cells[at(c)] ?? '').trim())
    rows.push({ line: i + 2, name: get('name'), address_line1: get('address_line1'), town: get('town'), postcode: get('postcode'), access_notes: get('access_notes'), geofence_m: get('geofence_m') })
  })
  if (rows.length === 0) return { rows: [], problem: 'The file has the column names but no sites.' }
  if (rows.length > MAX_SITE_ROWS) return { rows: [], problem: `That file has ${rows.length} sites. Import at most ${MAX_SITE_ROWS} at a time.` }
  return { rows, problem: null }
}

/** A postcode as the lookup service and the database see it: upper case, one space between the parts. */
export function normalisePostcode(pc: string): string {
  return pc.trim().replace(/\s+/g, ' ').toUpperCase()
}

/** The different postcodes in the file, in groups the lookup service accepts (at most 100 at a time). */
export function postcodeBatches(rows: SiteRow[], size = 100): string[][] {
  const unique = Array.from(new Set(rows.map((r) => normalisePostcode(r.postcode)).filter((p) => p !== '')))
  const out: string[][] = []
  for (let i = 0; i < unique.length; i += size) out.push(unique.slice(i, i + size))
  return out
}

/** Put each row's place on it (the town only fills a blank one). A postcode that was not found leaves no coordinates: the database says so. */
export function withPlaces(rows: SiteRow[], places: Map<string, Place>): PlacedRow[] {
  return rows.map((r) => {
    const p = places.get(normalisePostcode(r.postcode))
    return { ...r, town: r.town || p?.town || '', lat: p ? p.lat : null, lng: p ? p.lng : null }
  })
}

/** An example file to download, so the columns are never guessed. */
export function siteTemplate(): string {
  return ['name,address,town,postcode,access notes,on-site distance', 'Gym Colchester,1 High Street,Colchester,CO1 1AA,Key safe by the side door,150', ''].join('\r\n')
}
