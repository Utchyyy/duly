// Looking up the postcodes in a sites file (postcodes.io: free, no key). The rules are in siteImport.ts; this is the part that talks to the network.
import { postcodeBatches } from './siteImport.ts'
import type { Place, SiteRow } from './siteImport.ts'

/** The place of each postcode in the file. A postcode not found is simply left out; the database then says which line it was. */
export async function lookupPlaces(rows: SiteRow[]): Promise<Map<string, Place>> {
  const places = new Map<string, Place>()
  for (const batch of postcodeBatches(rows)) {
    const res = await fetch('https://api.postcodes.io/postcodes', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ postcodes: batch }) })
    if (!res.ok) throw new Error('The postcode lookup is not available right now. Try again in a minute.')
    const body = (await res.json()) as { result?: { query: string; result: { latitude: number; longitude: number; admin_district: string | null; parish?: string | null } | null }[] }
    for (const item of body.result ?? []) {
      if (item.result) places.set(item.query.trim().replace(/\s+/g, ' ').toUpperCase(), { lat: item.result.latitude, lng: item.result.longitude, town: item.result.admin_district ?? item.result.parish ?? '' })
    }
  }
  return places
}
