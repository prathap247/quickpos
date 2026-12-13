import type { FastifyReply, FastifyRequest } from 'fastify';

/** The store of the till making the request (set by deviceAuth). */
export function storeId(req: FastifyRequest, _reply: FastifyReply): string {
  return req.storeId;
}
