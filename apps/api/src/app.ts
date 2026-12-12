import Fastify, { type FastifyInstance } from 'fastify';
import type pg from 'pg';
import { productRoutes } from './routes/products.js';
import { syncRoutes } from './routes/sync.js';

export interface AppDeps {
  pool: pg.Pool;
  logger?: boolean;
}

/**
 * Builds the API. Auth is not in yet (M3): every request is scoped to the
 * store named in the x-store-id header so the data model is multi-store
 * from day one.
 */
export function buildApp({ pool, logger = true }: AppDeps): FastifyInstance {
  const app = Fastify({ logger });

  app.get('/health', async () => {
    await pool.query('SELECT 1');
    return { ok: true };
  });

  app.register(productRoutes(pool), { prefix: '/v1' });
  app.register(syncRoutes(pool), { prefix: '/v1' });
  return app;
}
