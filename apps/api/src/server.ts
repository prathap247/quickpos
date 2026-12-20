import { buildApp } from './app.js';
import { createPool } from './db/pool.js';
import { migrate } from './db/migrate.js';
import { mailerFromEnv } from './alerts/email.js';
import { askFromEnv } from './owner/ask.js';
import { startAlertScheduler } from './alerts/low-stock.js';

// Log and keep serving: one failed background task must not take every till offline.
process.on('unhandledRejection', (err) => console.error('unhandled rejection:', err));

const pool = createPool();
if (process.env.MIGRATE_ON_START !== 'false') await migrate(pool);
const mailer = mailerFromEnv();
// Railway sets RAILWAY_PUBLIC_DOMAIN; elsewhere set PUBLIC_URL for links in emails.
const publicUrl =
  process.env.PUBLIC_URL?.trim() || (process.env.RAILWAY_PUBLIC_DOMAIN ? `https://${process.env.RAILWAY_PUBLIC_DOMAIN}` : undefined);
const app = buildApp({ pool, trustProxy: process.env.TRUST_PROXY === 'true', mailer, publicUrl, ask: askFromEnv() });
const port = Number(process.env.PORT ?? 3000);
await app.listen({ port, host: process.env.HOST ?? '0.0.0.0' });
const stopAlerts = mailer ? startAlertScheduler(pool, mailer, app.log, publicUrl) : undefined;
if (!mailer) app.log.info('low stock emails are off: set RESEND_API_KEY and ALERT_FROM_EMAIL to turn them on');

for (const sig of ['SIGINT', 'SIGTERM'] as const) {
  process.once(sig, async () => {
    stopAlerts?.();
    // Always exit, even if closing hangs on a dropped database connection.
    setTimeout(() => process.exit(0), 10_000).unref();
    try {
      await app.close();
      await pool.end();
    } catch (e) {
      console.error('shutdown:', e);
    }
    process.exit(0);
  });
}
