import pg from 'pg';

// bigint columns hold cents; values stay well inside Number.MAX_SAFE_INTEGER.
pg.types.setTypeParser(pg.types.builtins.INT8, (v) => {
  const n = Number(v);
  if (!Number.isSafeInteger(n)) throw new RangeError(`int8 out of range: ${v}`);
  return n;
});

export function createPool(connectionString = process.env.DATABASE_URL): pg.Pool {
  if (!connectionString) throw new Error('DATABASE_URL is not set (see apps/api/.env.example)');
  const pool = new pg.Pool({ connectionString, max: 10, connectionTimeoutMillis: 10_000, idleTimeoutMillis: 30_000 });
  // An idle connection dropped by the database (Neon suspends idle computes)
  // emits 'error' on the pool; without a listener that would stop the server.
  pool.on('error', (err) => console.error('database connection lost (will reconnect):', err.message));
  return pool;
}

/**
 * Runs [work] in one transaction on its own connection. Commits when [work]
 * returns and [commit] agrees, else rolls back. If [work] throws, rolls back
 * and rethrows. A connection whose rollback also failed is thrown away, not
 * handed to the next request half-way through a broken transaction.
 */
export async function inTransaction<T>(
  pool: pg.Pool,
  work: (client: pg.PoolClient) => Promise<T>,
  commit: (result: T) => boolean = () => true,
): Promise<T> {
  const client = await pool.connect();
  let broken: Error | undefined;
  try {
    await client.query('BEGIN');
    const result = await work(client);
    await client.query(commit(result) ? 'COMMIT' : 'ROLLBACK');
    return result;
  } catch (e) {
    await client.query('ROLLBACK').catch((rollbackErr: Error) => {
      broken = rollbackErr;
    });
    throw e;
  } finally {
    client.release(broken);
  }
}
