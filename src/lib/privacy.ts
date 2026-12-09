// The privacy notice's content, and the small rules for the account page. Pure, so it can be tested. The content follows docs/privacy/dpia.md (the
// data map and the processors) and docs/privacy/retention-schedule.md; when those change, change this.
//
// STATUS: DRAFT. The wording and the retention periods are proposals for Duly's data protection lead and counsel to confirm (see the DPIA). The page
// shows a banner saying so until NOTICE_STATUS is changed to 'final'. Who to contact is not invented here: set VITE_PRIVACY_CONTACT_EMAIL.

export const NOTICE_STATUS: 'draft' | 'final' = 'draft'

/** The address for privacy questions, if one has been set for this deployment. */
export function privacyContact(): string | null {
  const v = (import.meta as { env?: Record<string, string | undefined> }).env?.VITE_PRIVACY_CONTACT_EMAIL
  return v && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v) ? v : null
}

export const WHAT_WE_HOLD: { who: string; data: string }[] = [
  { who: 'Enterprise staff and people at a site', data: 'Your name or email, your role, which sites you can see, and what you decided (such as accepting a vendor’s evidence, judging a visit or reporting a problem).' },
  { who: 'Staff of a cleaning company (vendor)', data: 'Your email, name, role and what you changed.' },
  { who: 'Cleaners', data: 'Your name, phone and email; which visits you are on; the time and place you checked in and out; the checklist you ticked; and the photos you took, with when and where.' },
  { who: 'People in the labour pool (switched off for now)', data: 'Your name, phone, home town, availability, DBS status and the screening scores you gave yourself.' },
  { who: 'People invited before they have signed in', data: 'Your email address and the role you were invited to, held until you first sign in (it then becomes your membership) or the invitation is withdrawn. The administrator who invited you and Duly can see it.' },
  { who: 'Vendors’ company documents', data: 'Insurance, ISO, CHAS and Companies House evidence a vendor chooses to upload, which can name people. Once Duly has onboarded a vendor, every Enterprise on Duly can open these company documents and accept or reject them as its own check. Personal checks (DBS, right to work) are never shown to Enterprises.' },
  { who: 'People named in a complaint or seen in a photo', data: 'Whatever the complaint or photo happens to contain.' },
  { who: 'People about whom a safeguarding concern is raised', data: 'The description the reporter typed. Only the reporter and Duly can see it.' },
]

export const WHERE_IT_GOES: { who: string; what: string }[] = [
  { who: 'Supabase', what: 'Our database, sign-in and file storage (Ireland).' },
  { who: 'Vercel', what: 'Hosts this website.' },
  { who: 'Resend', what: 'Sends notification emails: your email address and the text of the notification, which never carries pay, amounts, street addresses, access notes or safeguarding detail.' },
  { who: 'Anthropic (only if someone chooses AI drafting)', what: 'The text a buyer pastes or uploads to draft a brief. Nothing is sent unless a person chooses to draft.' },
  { who: 'postcodes.io', what: 'The postcode of a site, to find its town and coordinates. No person is identified.' },
]

export const HOW_LONG: { data: string; period: string }[] = [
  { data: 'Your account and profile', period: 'While your account lasts; erased when you ask and we can (see below).' },
  { data: 'Check-in and photo locations', period: 'The exact coordinates are cleared after 13 months; the time and whether you were on site are kept.' },
  { data: 'Invitations not yet used', period: 'Until you first sign in or the invitation is withdrawn. They do not yet expire on their own; we propose to delete any still unused 12 months after they were made.' },
  { data: 'Photos', period: 'Kept as long as an Enterprise may need them as a record of the work (we propose 24 months).' },
  { data: 'Notifications', period: '12 months.' },
  { data: 'Complaints and the visit record', period: 'Six years, the period for contract claims.' },
  { data: 'DBS application forms', period: 'Cleared 12 months after the outcome.' },
  { data: 'Lapsed personal checks (DBS, right to work)', period: 'Deleted 12 months after they lapse.' },
  { data: 'Text pasted into AI drafting', period: 'Cleared 6 months after the draft is approved or rejected.' },
  { data: 'The audit trail (who changed what)', period: 'Six years.' },
]

export const YOUR_RIGHTS: string[] = [
  'See and download your data: on your Account page, choose “Download my data”.',
  'Correct it: on your Account page you can change your name and phone number; ask your organisation’s administrator to change anything else.',
  'Ask for it to be erased: on your Account page, choose “Ask for my account to be erased”. Duly staff carry it out. Some records have to stay without naming you (for example a photo or a complaint that is part of a visit’s record, payments and the audit trail), and we cannot erase someone who is the only administrator of an organisation that still has work in progress until another is added.',
  'Complain to the Information Commissioner’s Office if you think we have handled your data wrongly.',
]

/** A reason the profile cannot be saved, or null. The database allows more; this keeps the form sensible. */
export function profileProblem(name: string, phone: string): string | null {
  if (name.trim().length === 0) return 'Enter your name.'
  if (name.trim().length > 120) return 'Your name is too long (at most 120 characters).'
  if (phone.trim().length > 30) return 'That phone number is too long.'
  if (phone.trim() !== '' && !/^[+()\d\s-]{6,30}$/.test(phone.trim())) return 'A phone number can have digits, spaces, + ( ) and -.'
  return null
}

/** The file name for a downloaded copy of a person's data. */
export function exportFileName(today = new Date()): string {
  return `duly-my-data-${today.toISOString().slice(0, 10)}.json`
}

/** What the person sees about their latest erasure request. */
export function erasureStatusText(r: { status: string; requested_at: string; decided_at: string | null; decision_note: string | null } | null): { text: string; open: boolean } | null {
  if (!r) return null
  const day = (iso: string) => new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' })
  if (r.status === 'requested') return { text: `You asked for your account to be erased on ${day(r.requested_at)}. Duly staff will carry it out, or tell you why they cannot.`, open: true }
  if (r.status === 'declined') return { text: `Your request on ${day(r.requested_at)} was not carried out${r.decision_note ? `: ${r.decision_note}` : '.'} You can ask again.`, open: false }
  if (r.status === 'withdrawn') return { text: `You withdrew your request on ${day(r.decided_at ?? r.requested_at)}.`, open: false }
  return null
}
