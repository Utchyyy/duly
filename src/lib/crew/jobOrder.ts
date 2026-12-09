// The order of a cleaner's own job list: visits still to come first, soonest first, then earlier ones, newest first. The list used to follow when
// each person was assigned, which with a standing rota put visits out of date order. A plain ordering of the person's own list by date, nothing
// the database ranks.

type Dated = { job: { scheduled_start: string; scheduled_end: string } | null }

export function orderCrewJobs<T extends Dated>(rows: T[], now: Date = new Date()): { upcoming: T[]; earlier: T[] } {
  const withJob = rows.filter((r): r is T & { job: NonNullable<T['job']> } => r.job !== null)
  const t = now.getTime()
  const upcoming = withJob.filter((r) => new Date(r.job.scheduled_end).getTime() >= t).sort((a, b) => a.job.scheduled_start.localeCompare(b.job.scheduled_start))
  const earlier = withJob.filter((r) => new Date(r.job.scheduled_end).getTime() < t).sort((a, b) => b.job.scheduled_start.localeCompare(a.job.scheduled_start))
  return { upcoming, earlier }
}
