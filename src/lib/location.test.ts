import assert from 'node:assert/strict'
import { test } from 'node:test'
import { liveLocation, locationProblem } from './location.ts'

type Ok = (p: { coords: { latitude: number; longitude: number; accuracy: number } }) => void
type Err = (e: { code: number }) => void

/** A geolocation that plays a script of readings and errors at given times, and records how it was asked. */
function fake(script: { at: number; ok?: { lat: number; lng: number; accuracy: number }; err?: number }[]) {
  const asked: { opts?: PositionOptions; cleared: boolean } = { cleared: false }
  return {
    asked,
    geo: {
      watchPosition(success: Ok, error: Err, opts?: PositionOptions) {
        asked.opts = opts
        for (const s of script)
          setTimeout(() => {
            if (asked.cleared) return
            if (s.ok) success({ coords: { latitude: s.ok.lat, longitude: s.ok.lng, accuracy: s.ok.accuracy } })
            else error({ code: s.err ?? 2 })
          }, s.at)
        return 7
      },
      clearWatch() {
        asked.cleared = true
      },
    } as unknown as Pick<Geolocation, 'watchPosition' | 'clearWatch'>,
  }
}

test('asks for a fresh high-accuracy reading, never a remembered one', async () => {
  const f = fake([{ at: 1, ok: { lat: 51.9, lng: 0.9, accuracy: 10 } }])
  await liveLocation({ geo: f.geo, waitMs: 200 })
  assert.equal(f.asked.opts?.maximumAge, 0)
  assert.equal(f.asked.opts?.enableHighAccuracy, true)
})

test('a good reading returns at once and stops listening', async () => {
  const f = fake([{ at: 1, ok: { lat: 51.9, lng: 0.9, accuracy: 20 } }])
  const r = await liveLocation({ geo: f.geo, waitMs: 500 })
  assert.deepEqual(r, { ok: true, fix: { lat: 51.9, lng: 0.9, accuracy: 20 } })
  assert.equal(f.asked.cleared, true)
})

test('a rough first reading waits for a sharper one, and takes the best when time runs out', async () => {
  const f = fake([{ at: 1, ok: { lat: 1, lng: 1, accuracy: 900 } }, { at: 20, ok: { lat: 2, lng: 2, accuracy: 200 } }])
  const r = await liveLocation({ geo: f.geo, waitMs: 80, goodEnoughM: 50 })
  assert.deepEqual(r, { ok: true, fix: { lat: 2, lng: 2, accuracy: 200 } })
})

test('a refusal is final straight away and says so', async () => {
  const f = fake([{ at: 1, err: 1 }])
  assert.deepEqual(await liveLocation({ geo: f.geo, waitMs: 500 }), { ok: false, reason: 'denied' })
})

test('no reading at all is reported as unavailable or too slow, not as a position', async () => {
  assert.deepEqual(await liveLocation({ geo: fake([{ at: 1, err: 2 }]).geo, waitMs: 40 }), { ok: false, reason: 'unavailable' })
  assert.deepEqual(await liveLocation({ geo: fake([]).geo, waitMs: 40 }), { ok: false, reason: 'timeout' })
})

test('a device with no geolocation is unsupported, and every reason has a plain message', async () => {
  assert.deepEqual(await liveLocation({ geo: null }), { ok: false, reason: 'unsupported' })
  for (const r of ['denied', 'unavailable', 'timeout', 'unsupported'] as const) assert.ok(locationProblem(r).length > 20)
})
