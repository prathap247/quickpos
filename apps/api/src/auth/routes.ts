import type { FastifyPluginAsync, FastifyReply, FastifyRequest } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { hashKey, newDeviceKey, newId, verifyPassword } from './crypto.js';

declare module 'fastify' {
  interface FastifyRequest {
    /** Set by deviceAuth from the till's key. */
    storeId: string;
    deviceId: string;
  }
}

/** Failed logins per email and per address: at most 5 in 15 minutes. */
export class LoginLimiter {
  private hits = new Map<string, number[]>();
  constructor(private max = 5, private windowMs = 15 * 60_000) {}
  blocked(keys: string[], now = Date.now()): boolean {
    return keys.some((k) => (this.hits.get(k) ?? []).filter((t) => now - t < this.windowMs).length >= this.max);
  }
  fail(keys: string[], now = Date.now()) {
    for (const k of keys) this.hits.set(k, [...(this.hits.get(k) ?? []).filter((t) => now - t < this.windowMs), now]);
  }
  clear(keys: string[]) {
    for (const k of keys) this.hits.delete(k);
  }
}

// A fixed hash so a wrong email costs the same time as a wrong password.
export const DUMMY_HASH = 'scrypt$16384$8$1$AAAAAAAAAAAAAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';

export const authRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    const limiter = new LoginLimiter();

    /**
     * POST /v1/auth/register-device — the owner signs in once on a till.
     * Returns a key for that till only; the password is never kept there.
     */
    app.post('/auth/register-device', async (req, reply) => {
      const body = z
        .object({
          email: z.string().trim().min(3).max(200),
          password: z.string().min(1).max(200),
          deviceName: z.string().trim().min(1).max(100),
        })
        .safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      const { email, password, deviceName } = body.data;
      const keys = [`e:${email.toLowerCase()}`, `ip:${req.ip}`];
      if (limiter.blocked(keys)) return reply.code(429).send({ error: 'Too many attempts. Try again in 15 minutes.' });

      const u = (
        await pool.query<{ id: string; store_id: string; password_hash: string; store_name: string }>(
          `SELECT u.id, u.store_id, u.password_hash, s.name AS store_name
           FROM users u JOIN stores s ON s.id = u.store_id WHERE lower(u.email) = lower($1)`,
          [email],
        )
      ).rows[0];
      const ok = await verifyPassword(password, u?.password_hash ?? DUMMY_HASH);
      if (!u || !ok) {
        limiter.fail(keys);
        return reply.code(401).send({ error: 'Email or password is wrong' });
      }
      limiter.clear(keys);
      const key = newDeviceKey();
      const deviceId = newId('dev');
      await pool.query(`INSERT INTO devices (id, store_id, name, key_hash, created_by) VALUES ($1,$2,$3,$4,$5)`, [
        deviceId,
        u.store_id,
        deviceName,
        hashKey(key),
        u.id,
      ]);
      req.log.info({ deviceId, storeId: u.store_id }, 'device registered');
      return { deviceId, deviceKey: key, storeId: u.store_id, storeName: u.store_name };
    });
  };

/** onRequest hook: every /v1 data route needs "Authorization: Bearer <device key>". */
export const deviceAuth = (pool: pg.Pool) => async (req: FastifyRequest, reply: FastifyReply) => {
  const h = req.headers.authorization;
  const key = h?.startsWith('Bearer ') ? h.slice(7).trim() : undefined;
  if (!key) return reply.code(401).send({ error: 'Sign in required: connect this till again' });
  const d = (
    await pool.query<{ id: string; store_id: string }>(
      `UPDATE devices SET last_seen_at = now()
       WHERE key_hash = $1 AND revoked_at IS NULL
       RETURNING id, store_id`,
      [hashKey(key)],
    )
  ).rows[0];
  if (!d) return reply.code(401).send({ error: 'This till is not connected or was blocked: connect it again' });
  req.storeId = d.store_id;
  req.deviceId = d.id;
};
