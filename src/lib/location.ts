// A live fix of where the device is now, for checking in. Pure apart from the geolocation object it is given, so it can be tested.
//
// The browser's default is to hand back a position it worked out a minute ago (`maximumAge`) and, when it cannot, to say nothing. A check-in must
// be where the person is now, so this asks for a fresh high-accuracy reading, keeps listening for a few seconds for a sharper one (the first fix
// indoors is often a rough one from the network), and says why when it cannot: location refused, no signal for it, or too slow.

export type Fix = { lat: number; lng: number; accuracy: number | null }
export type LocationFailure = 'unsupported' | 'denied' | 'unavailable' | 'timeout'
export type LocationResult = { ok: true; fix: Fix } | { ok: false; reason: LocationFailure }

type Geo = Pick<Geolocation, 'watchPosition' | 'clearWatch'>

/**
 * Waits up to `waitMs` for a fresh position. Returns at once when a reading is within `goodEnoughM` metres; otherwise the best reading it had
 * when the time ran out; with none, the reason. A refusal is final straight away.
 */
export function liveLocation(opts: { waitMs?: number; goodEnoughM?: number; geo?: Geo | null } = {}): Promise<LocationResult> {
  const waitMs = opts.waitMs ?? 15000
  const goodEnoughM = opts.goodEnoughM ?? 75
  const geo = opts.geo === undefined ? (typeof navigator !== 'undefined' && 'geolocation' in navigator ? navigator.geolocation : null) : opts.geo
  return new Promise((resolve) => {
    if (!geo) return resolve({ ok: false, reason: 'unsupported' })
    let best: Fix | null = null
    let lastError: LocationFailure = 'timeout'
    let finished = false
    const h: { watch?: number; timer?: ReturnType<typeof setTimeout> } = {}
    const finish = (r: LocationResult) => {
      if (finished) return
      finished = true
      if (h.timer !== undefined) clearTimeout(h.timer)
      if (h.watch !== undefined) geo.clearWatch(h.watch)
      resolve(r)
    }
    h.timer = setTimeout(() => finish(best ? { ok: true, fix: best } : { ok: false, reason: lastError }), waitMs)
    h.watch = geo.watchPosition(
      (p) => {
        const fix: Fix = { lat: p.coords.latitude, lng: p.coords.longitude, accuracy: Number.isFinite(p.coords.accuracy) ? p.coords.accuracy : null }
        if (!best || (fix.accuracy ?? Infinity) < (best.accuracy ?? Infinity)) best = fix
        if ((fix.accuracy ?? Infinity) <= goodEnoughM) finish({ ok: true, fix })
      },
      (e) => {
        // 1 = permission denied, 2 = position unavailable, 3 = timeout
        if (e.code === 1) return finish({ ok: false, reason: 'denied' })
        lastError = e.code === 2 ? 'unavailable' : 'timeout'
      },
      { enableHighAccuracy: true, maximumAge: 0, timeout: waitMs },
    )
    // A fake or very fast geolocation may already have finished before `watch` was assigned.
    if (finished) geo.clearWatch(h.watch)
  })
}

/** What to tell the person when no position could be had, and what to do about it. */
export function locationProblem(reason: LocationFailure): string {
  switch (reason) {
    case 'denied':
      return 'Location is switched off for Duly, so we cannot tell you are on site. Allow location for this site in your phone or browser settings, then try again.'
    case 'unavailable':
      return 'Your device could not work out where you are. Move near a window or outside, check location is on, then try again.'
    case 'timeout':
      return 'Finding your location took too long. Try again.'
    case 'unsupported':
      return 'This device cannot share its location.'
  }
}
