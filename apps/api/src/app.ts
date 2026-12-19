import Fastify, { type FastifyInstance } from 'fastify';
import type pg from 'pg';
import { authRoutes, deviceAuth } from './auth/routes.js';
import { ownerRoutes } from './owner/routes.js';
import type { Mailer } from './alerts/email.js';
import { loyaltyRoutes } from './routes/loyalty.js';
import { productRoutes } from './routes/products.js';
import { stockRoutes } from './routes/stock.js';
import { syncRoutes } from './routes/sync.js';
import { errorHandler } from './errors.js';

export interface AppDeps {
  pool: pg.Pool;
  logger?: boolean;
  /** Behind a proxy (Railway, Azure): use X-Forwarded-For for the client address. */
  trustProxy?: boolean;
  /** Sends low stock emails; without one, the owner page says email is not set up. */
  mailer?: Mailer;
  /** This server's public address, for links in emails. */
  publicUrl?: string;
}

/**
 * Builds the API. Tills authenticate with a device key; the store is taken
 * from the key, never from the request.
 */
export function buildApp({ pool, logger = true, trustProxy = false, mailer, publicUrl }: AppDeps): FastifyInstance {
  const app = Fastify({
    logger: logger && { redact: ['req.headers.authorization', 'req.body.password'] },
    trustProxy,
    bodyLimit: 5 * 1024 * 1024,
  });
  app.decorateRequest('storeId', '');
  app.decorateRequest('deviceId', '');

  app.setErrorHandler(errorHandler);

  app.get('/health', async (_req, reply) => {
    try {
      await pool.query('SELECT 1');
      return { ok: true };
    } catch {
      return reply.code(503).send({ ok: false, error: 'database unreachable' });
    }
  });

  app.register(ownerRoutes(pool, { mailer, publicUrl }));
  app.register(authRoutes(pool), { prefix: '/v1' });
  app.register(
    async (api) => {
      api.addHook('onRequest', deviceAuth(pool));
      api.register(productRoutes(pool));
      api.register(syncRoutes(pool));
      api.register(stockRoutes(pool));
      api.register(loyaltyRoutes(pool));
    },
    { prefix: '/v1' },
  );
  return app;
}
