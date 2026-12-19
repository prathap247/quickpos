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
