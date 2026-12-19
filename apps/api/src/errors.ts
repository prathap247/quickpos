import type { FastifyError, FastifyReply, FastifyRequest } from 'fastify';
import { esc, page } from './owner/html.js';

/**
 * Maps any error a route did not handle to a safe answer. Database details
 * never reach a till or a browser; they go to the log.
 *
 * - 4xx from Fastify (bad JSON, body too large): passed through.
 * - Data the database refuses (bad value, duplicate, missing parent): 400 or
 *   409, so a till parks that one record instead of retrying it forever.
 * - Database unreachable or restarting: 503, so tills back off and retry.
 * - Anything else: 500.
 */
export function classify(err: FastifyError & { code?: string }): { status: number; message: string } {
  if (err.statusCode && err.statusCode >= 400 && err.statusCode < 500) return { status: err.statusCode, message: err.message };
  const code = typeof err.code === 'string' ? err.code : '';
  if (code === '23505') return { status: 409, message: 'That record already exists.' };
  if (/^(22|23)/.test(code)) return { status: 400, message: 'The server could not store this record: some of its data is not valid.' };
  if (/^(08|53|57P)/.test(code) || ['ECONNREFUSED', 'ECONNRESET', 'ETIMEDOUT', 'ENOTFOUND'].includes(code) || /timeout exceeded when trying to connect/i.test(err.message)) {
    return { status: 503, message: 'The server is busy or restarting. Try again in a minute.' };
  }
  return { status: 500, message: 'Something went wrong on the server. Try again.' };
}

export function errorHandler(err: FastifyError, req: FastifyRequest, reply: FastifyReply) {
  const { status, message } = classify(err);
  if (status >= 500) req.log.error({ err }, 'request failed');
  else req.log.warn({ err: { message: err.message, code: (err as { code?: string }).code } }, 'request refused');
  if (status === 503) reply.header('retry-after', '30');
  if (req.url.startsWith('/owner')) {
    return reply
      .code(status)
      .type('text/html')
      .send(
        page(
          'QuickPOS',
          `<main style="max-width:560px;margin:12vh auto;padding:0 20px"><section class="card"><h2>${status === 503 ? 'Please try again in a minute' : 'That did not work'}</h2>
          <p>${esc(message)} Nothing you saved before was lost.</p><p><a class="btn" href="/owner">Back to the owner page</a></p></section></main>`,
        ),
      );
  }
  return reply.code(status).send({ error: message });
}
