import type { FastifyReply, FastifyRequest } from 'fastify';

/** Temporary store scoping until staff/owner auth lands in M3. */
export function storeId(req: FastifyRequest, reply: FastifyReply): string | undefined {
  const id = req.headers['x-store-id'];
  if (typeof id !== 'string' || id.length === 0 || id.length > 64) {
    reply.code(400).send({ error: 'x-store-id header is required' });
    return undefined;
  }
  return id;
}
