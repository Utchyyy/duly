export type AuthProblem = { text: string; limited: boolean }

/**
 * What to tell a person when asking for a sign-in code fails. A cooldown ("only request this after N seconds") is different from the email
 * limit, which blocks everyone for a while and is not their doing: for that one we say so, say it clears by itself, and point to a password.
 */
export function friendlyAuthMessage(message: string): AuthProblem {
  const wait = /after (\d+) seconds?/i.exec(message)
  if (wait) {
    return { limited: false, text: `A code was sent a moment ago. Check your inbox and spam folder, or wait ${wait[1]} seconds and ask for another.` }
  }
  if (/rate limit|too many|over_email_send_rate_limit/i.test(message)) {
    return {
      limited: true,
      text: 'We cannot send sign-in emails for a short while: too many have gone out. This clears by itself, usually within the hour, and it is not your fault. If you have set a password, sign in with that. Otherwise try again later, or ask your administrator.',
    }
  }
  return { limited: false, text: message }
}
