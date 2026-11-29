import { createFileRoute } from '@tanstack/react-router'

/**
 * Removes the storage files Duly's retention rules say are due. Not for browsers: it needs the CRON_SECRET, so only a scheduler can call it.
 * GET works as well as POST so a scheduler that only makes GET requests can call it.
 */
async function handle({ request }: { request: Request }): Promise<Response> {
  const { handleStorage } = await import('#/lib/retention/storage.server')
  return handleStorage(request)
}

export const Route = createFileRoute('/api/retention/storage')({
  server: { handlers: { GET: handle, POST: handle } },
})
