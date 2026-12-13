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
    await client.query('ROLLBACK');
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
