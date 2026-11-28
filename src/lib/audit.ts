// Wording for quality audits. The database works out the score (`record_quality_audit`); this only turns it into plain words.

export type AuditResult = 'pass' | 'fail' | 'na'

export const RESULT_LABEL: Record<AuditResult, string> = { pass: 'Pass', fail: 'Fail', na: 'Not applicable' }

/** 87.5 -> "88%". An audit with nothing to score shows a dash. */
export function scoreText(score: number | null | undefined): string {
  return score == null ? '–' : `${Math.round(score)}%`
}

/** The audit's items as the database wants them, leaving out areas not yet marked. */
export function auditItems(marks: Record<string, { result: AuditResult | null; note: string }>): { item_id: string; result: AuditResult; note: string }[] {
  return Object.entries(marks)
    .filter((e): e is [string, { result: AuditResult; note: string }] => e[1].result !== null)
    .map(([item_id, m]) => ({ item_id, result: m.result, note: m.note.trim() }))
}

/** What is left to mark, so the form can say so before the database has to refuse. */
export function auditProblem(marks: Record<string, { result: AuditResult | null; note: string }>): string | null {
  const items = auditItems(marks)
  if (items.length === 0) return 'Mark at least one area.'
  return null
}
