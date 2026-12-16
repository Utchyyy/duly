# Visit photos: filing, size and retention

Status: working policy for the product team. The retention periods need the data protection lead's and counsel's sign-off (see `docs/privacy/retention-schedule.md`).

## What we measured
One real visit (Puregym Colchester, 16 Dec): 38 after/before photos = 121.9 MB (average 3.2 MB, largest 5.8 MB), all camera originals. At that rate one site produces about 38 GB a year. The screens used the originals as thumbnails, which is also why a phone struggled.

## Filing
- Private bucket `evidence`, path `evidence/<job_id>/<area_id>/<file>`; one row in `evidence` per photo (kind, time, place, sub-section, optional plan item). `storage_path` is unique so a resend never duplicates.
- Focus-task photos live in `focus-evidence` as `<task id>/<pre|post>-<file>`; claim documents in `claim-evidence`.
- Every task (sub-section) needs at least one after photo before it counts as complete; `complete_job` and `approve_job` enforce it in SQL.

## Size
- The crew app shrinks every photo on the phone before upload (longest edge 1600 px, JPEG quality 0.8, `src/lib/image.ts`), about 0.2 to 0.4 MB each, so a visit like the one above is roughly 10 to 15 MB. If the phone cannot shrink it, the original is sent.
- Screens sign and load only photos not yet shown, and load them lazily.

## Retention (tiers)
1. Live (visit open, complaint window, payment): everything is kept.
2. Warm (until the period set in the `evidence_photos` rule): kept for disputes and audits.
3. Removed: the daily storage job deletes the file, keeps the evidence row, and screens say "Photo removed under the retention schedule". The rules `evidence_photos` and `orphan_files` are seeded OFF; nothing is removed until a person turns one on in Admin > Data retention.
- Hold: the job never removes a photo of a visit that is disputed or has an unresolved complaint (`private.photo_on_hold`, applied in `private.storage_due` and `worker_storage_finish`).
- Suggested starting point for counsel: remove file 13 months after the visit, keep the row and the ticks for six years.

## Not built: automatic before/after analysis
Comparing before and after images with a model is a good fit for the "intelligent analysis" ask, but it must follow the platform rule that AI output only appears as a draft a person approves: the result would go to `approval_queue` (never straight onto the visit), run server-side with the server-only `ANTHROPIC_API_KEY`, and needs a privacy decision first (photos can show people and premises; update the DPIA). The day report today lists photos per task for a person to compare.
