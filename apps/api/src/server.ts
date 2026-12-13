import { buildApp } from './app.js';
import { createPool } from './db/pool.js';
import { migrate } from './db/migrate.js';

const pool = createPool();
if (process.env.MIGRATE_ON_START !== 'false') await migrate(pool);
const app = buildApp({ pool, trustProxy: process.env.TRUST_PROXY === 'true' });
const port = Number(process.env.PORT ?? 3000);
await app.listen({ port, host: process.env.HOST ?? '0.0.0.0' });

for (const sig of ['SIGINT', 'SIGTERM'] as const) {
  process.once(sig, async () => {
    await app.close();
    await pool.end();
    process.exit(0);
  });
}
