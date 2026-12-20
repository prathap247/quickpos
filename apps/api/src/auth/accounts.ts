import type pg from 'pg';
import { hashPassword, newId } from './crypto.js';

export const MIN_PASSWORD = 10;

/** Creates a store and its owner (operator task, see src/cli.ts). */
export async function createStore(
  pool: pg.Pool,
  s: { storeId: string; storeName: string; ownerEmail: string; ownerName: string; password: string },
): Promise<{ userId: string }> {
  if (!/^[a-z0-9][a-z0-9-]{1,62}$/.test(s.storeId)) throw new Error('store id: lowercase letters, digits and dashes');
  if (s.password.length < MIN_PASSWORD) throw new Error(`password must be at least ${MIN_PASSWORD} characters`);
  const userId = newId('usr');
  const hash = await hashPassword(s.password);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query(
      `INSERT INTO stores (id, name) VALUES ($1, $2) ON CONFLICT (id) DO UPDATE SET name = excluded.name`,
      [s.storeId, s.storeName],
    );
    await client.query(
      `INSERT INTO users (id, store_id, email, name, role, password_hash) VALUES ($1,$2,$3,$4,'owner',$5)`,
      [userId, s.storeId, s.ownerEmail.trim(), s.ownerName, hash],
    );
    await client.query('COMMIT');
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
  return { userId };
}

export async function revokeDevice(pool: pg.Pool, deviceId: string): Promise<boolean> {
  const r = await pool.query('UPDATE devices SET revoked_at = now() WHERE id = $1 AND revoked_at IS NULL', [deviceId]);
  return (r.rowCount ?? 0) > 0;
}

export async function listDevices(pool: pg.Pool, storeId: string) {
  const r = await pool.query(
    `SELECT id, name, created_at, last_seen_at, revoked_at FROM devices WHERE store_id = $1 ORDER BY created_at`,
    [storeId],
  );
  return r.rows;
}

/**
 * Sets an owner's password (operator reset, or the owner on the owner page)
 * and signs out every owner page session for them. Tills stay connected:
 * they use their own keys, not the password.
 */
export async function setPassword(pool: pg.Pool, email: string, password: string): Promise<boolean> {
  if (password.length < MIN_PASSWORD) throw new Error(`password must be at least ${MIN_PASSWORD} characters`);
  const hash = await hashPassword(password);
  const r = await pool.query<{ id: string }>(`UPDATE users SET password_hash = $2 WHERE lower(email) = lower($1) RETURNING id`, [
    email.trim(),
    hash,
  ]);
  if (!r.rows[0]) return false;
  await pool.query(`DELETE FROM owner_sessions WHERE user_id = $1`, [r.rows[0].id]);
  return true;
}

/** Changes an owner's sign-in email. Refuses one another account uses. */
export async function changeEmail(pool: pg.Pool, from: string, to: string): Promise<'ok' | 'not-found' | 'taken' | 'invalid'> {
  const next = to.trim();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(next) || next.length > 200) return 'invalid';
  const taken = await pool.query(`SELECT 1 FROM users WHERE lower(email) = lower($1) AND lower(email) <> lower($2)`, [next, from.trim()]);
  if (taken.rowCount) return 'taken';
  const r = await pool.query(`UPDATE users SET email = $2 WHERE lower(email) = lower($1)`, [from.trim(), next]);
  return r.rowCount ? 'ok' : 'not-found';
}
