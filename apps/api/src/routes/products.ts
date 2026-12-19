import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { storeId } from './store.js';

const cents = z.number().int().min(0).max(100_000_000);

export const ProductInput = z.object({
  id: z.string().min(1).max(64),
  name: z.string().trim().min(1).max(200),
  category: z.string().max(100).nullish(),
  priceCents: cents,
  costCents: cents,
  memberPriceCents: cents.nullish(),
  gstFree: z.boolean().default(false),
  barcodes: z.array(z.string().trim().min(1).max(64)).max(20).default([]),
  active: z.boolean().default(true),
  /** Low stock alert at this many or fewer. Null uses the store default; left out keeps what the server has. */
  reorderAt: z.number().int().min(0).max(1_000_000).nullish(),
  /** 18+ only (alcohol, tobacco): the till asks for an ID check. Left out keeps what the server has. */
  ageRestricted: z.boolean().optional(),
});
export type ProductInput = z.infer<typeof ProductInput>;

interface ProductRow {
  id: string;
  name: string;
  category: string | null;
  price_cents: number;
  cost_cents: number;
  member_price_cents: number | null;
  gst_free: boolean;
  active: boolean;
  reorder_at: number | null;
  age_restricted: boolean;
  updated_at: Date;
  cursor: string;
  barcodes: string[];
}

const toJson = (r: ProductRow) => ({
  id: r.id,
  name: r.name,
  category: r.category,
  priceCents: r.price_cents,
  costCents: r.cost_cents,
  memberPriceCents: r.member_price_cents,
  gstFree: r.gst_free,
  active: r.active,
  reorderAt: r.reorder_at,
  ageRestricted: r.age_restricted,
  barcodes: r.barcodes,
  updatedAt: r.updated_at.toISOString(),
});

const SELECT = `
  SELECT p.*,
    to_char(p.updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS cursor,
    COALESCE(array_agg(b.code ORDER BY b.code) FILTER (WHERE b.code IS NOT NULL), '{}') AS barcodes
  FROM products p LEFT JOIN barcodes b ON b.product_id = p.id`;

/**
 * Creates or updates one product and its barcodes inside the caller's
 * transaction. False if the id belongs to another store.
 */
export async function saveProduct(client: pg.PoolClient, store: string, p: ProductInput): Promise<boolean> {
  const owner = await client.query<{ store_id: string }>('SELECT store_id FROM products WHERE id = $1', [p.id]);
  if (owner.rows[0] && owner.rows[0].store_id !== store) return false;
  await client.query(
    `INSERT INTO products (id, store_id, name, category, price_cents, cost_cents, member_price_cents, gst_free, active,
                           reorder_at, age_restricted, updated_at)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10, COALESCE($12, false), clock_timestamp())
     ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, category = EXCLUDED.category,
       price_cents = EXCLUDED.price_cents, cost_cents = EXCLUDED.cost_cents,
       member_price_cents = EXCLUDED.member_price_cents, gst_free = EXCLUDED.gst_free,
       active = EXCLUDED.active,
       reorder_at = CASE WHEN $11 THEN EXCLUDED.reorder_at ELSE products.reorder_at END,
       age_restricted = COALESCE($12, products.age_restricted),
       updated_at = clock_timestamp()`,
    [p.id, store, p.name, p.category ?? null, p.priceCents, p.costCents, p.memberPriceCents ?? null, p.gstFree, p.active,
     p.reorderAt ?? null, p.reorderAt !== undefined, p.ageRestricted ?? null],
  );
  await client.query('DELETE FROM barcodes WHERE product_id = $1', [p.id]);
  for (const code of new Set(p.barcodes)) {
    await client.query(
      `INSERT INTO barcodes (store_id, code, product_id) VALUES ($1, $2, $3)
       ON CONFLICT (store_id, code) DO UPDATE SET product_id = EXCLUDED.product_id`,
      [store, code, p.id],
    );
  }
  return true;
}

export const productRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    /**
     * GET /v1/products?since=ISO&limit=N
     * The register pulls changes since its last cursor (server wins on prices).
     * Includes inactive products so registers can hide them.
     */
    app.get('/products', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const q = z
        .object({
          since: z.iso.datetime({ offset: true }).optional(),
          q: z.string().max(100).optional(),
          limit: z.coerce.number().int().min(1).max(1000).default(500),
        })
        .safeParse(req.query);
      if (!q.success) return reply.code(400).send({ error: z.prettifyError(q.error) });
      const { since, limit } = q.data;
      const { rows } = await pool.query<ProductRow>(
        `${SELECT}
         WHERE p.store_id = $1
           AND ($2::timestamptz IS NULL OR p.updated_at > $2)
           AND ($3::text IS NULL OR p.name ILIKE '%' || $3 || '%')
         GROUP BY p.id ORDER BY p.updated_at, p.id LIMIT $4`,
        [store, since ?? null, q.data.q ?? null, limit],
      );
      // Cursor keeps microseconds so the next pull does not repeat the last row.
      const last = rows.at(-1);
      return { products: rows.map(toJson), cursor: last ? last.cursor : (since ?? null) };
    });

    app.get<{ Params: { code: string } }>('/products/barcode/:code', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const { rows } = await pool.query<ProductRow>(
        `${SELECT} WHERE p.store_id = $1 AND p.id =
           (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $2)
         GROUP BY p.id`,
        [store, req.params.code],
      );
      if (!rows[0]) return reply.code(404).send({ error: 'not found' });
      return toJson(rows[0]);
    });

    /** PUT /v1/products — create or update a batch (back office, CSV import). */
    app.put('/products', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const body = z.object({ products: z.array(ProductInput).min(1).max(1000) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });

      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        await client.query(
          `INSERT INTO stores (id, name) VALUES ($1, $1) ON CONFLICT (id) DO NOTHING`,
          [store],
        );
        for (const p of body.data.products) {
          if (!(await saveProduct(client, store, p))) {
            await client.query('ROLLBACK');
            return reply.code(409).send({ error: `product ${p.id} belongs to another store` });
          }
        }
        await client.query('COMMIT');
        return { saved: body.data.products.length };
      } catch (e) {
        await client.query('ROLLBACK').catch(() => {});
        throw e;
      } finally {
        client.release();
      }
    });
  };
