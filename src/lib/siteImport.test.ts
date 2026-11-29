import assert from 'node:assert/strict'
import { test } from 'node:test'
import { normalisePostcode, postcodeBatches, siteRowsFromCsv, siteTemplate, withPlaces } from './siteImport.ts'

test('a sites file becomes rows with their line, loose headers accepted', () => {
  const r = siteRowsFromCsv('Site Name,Address,City,Post Code,Access,Geofence (m)\r\nGym North,1 High St,Colchester,co1  1aa,Key safe,200\r\n\r\nGym South,,,IP1 1AA,,\r\n')
  assert.equal(r.problem, null)
  assert.deepEqual(r.rows, [
    { line: 2, name: 'Gym North', address_line1: '1 High St', town: 'Colchester', postcode: 'co1  1aa', access_notes: 'Key safe', geofence_m: '200' },
    { line: 4, name: 'Gym South', address_line1: '', town: '', postcode: 'IP1 1AA', access_notes: '', geofence_m: '' },
  ])
})

test('a file that cannot be used says why', () => {
  assert.match(siteRowsFromCsv('').problem!, /empty/)
  assert.match(siteRowsFromCsv('name,town\nGym,Colchester').problem!, /Missing: postcode/)
  assert.match(siteRowsFromCsv('foo,bar\n1,2').problem!, /Missing: name, postcode/)
  assert.match(siteRowsFromCsv('name,postcode\n').problem!, /no sites/)
  const many = 'name,postcode\n' + Array.from({ length: 201 }, (_, i) => `Site ${i},CO1 1AA`).join('\n')
  assert.match(siteRowsFromCsv(many).problem!, /at most 200/)
  assert.match(siteRowsFromCsv('name,postcode\n' + 'x'.repeat(300_000)).problem!, /too big/)
})

test('postcodes are tidied and sent to the lookup in groups of at most 100, each once', () => {
  assert.equal(normalisePostcode('  co1   1aa '), 'CO1 1AA')
  const rows = Array.from({ length: 250 }, (_, i) => ({ line: i + 2, name: `S${i}`, address_line1: '', town: '', postcode: `AB${i} 1CD`, access_notes: '', geofence_m: '' }))
  const batches = postcodeBatches([...rows, { ...rows[0]!, postcode: 'ab0  1cd' }, { ...rows[1]!, postcode: '' }])
  assert.deepEqual(batches.map((b) => b.length), [100, 100, 50])
  assert.equal(new Set(batches.flat()).size, 250)
})

test('each row gets its place, a missing postcode leaves none, and the town only fills a blank', () => {
  const rows = siteRowsFromCsv('name,town,postcode\nA,Mytown,CO1 1AA\nB,,co1 1aa\nC,,ZZ9 9ZZ').rows
  const placed = withPlaces(rows, new Map([['CO1 1AA', { lat: 51.8892, lng: 0.9042, town: 'Colchester' }]]))
  assert.deepEqual(placed.map((p) => [p.town, p.lat, p.lng]), [['Mytown', 51.8892, 0.9042], ['Colchester', 51.8892, 0.9042], ['', null, null]])
})

test('the template is a file the importer accepts', () => {
  const r = siteRowsFromCsv(siteTemplate())
  assert.equal(r.problem, null); assert.equal(r.rows.length, 1); assert.equal(r.rows[0]!.geofence_m, '150')
})
