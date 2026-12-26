import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { storeId } from './store.js';

/**
 * A stock change made on a till: a delivery received, an adjustment
 * (damaged, expired, stolen, found) or a stocktake count. Sales and refunds
 * move stock on their own when they sync (routes/sync.ts).
 */
export const StockMoveInput = z.object({
  id: z.string().min(1).max(64),
  productId: z.string().min(1).max(64),
  quantity: z
    .number()
    .int()
    // Grams for weighed products: up to 10 tonnes, the same limit as a sale line.
    .min(-10_000_000)
    .max(10_000_000)
    .refine((q) => q !== 0, 'quantity must not be 0'),
  reason: z.enum(['receive', 'adjust', 'stocktake']),
  note: z.string().max(200).nullish(),
  staffName: z.string().max(100).nullish(),
  unitCostCents: z.number().int().min(0).max(100_000_000).nullish(),
  /** Best-before date of a delivery (YYYY-MM-DD): makes it a batch. */
  expiresOn: z.iso.date().nullish(),
  createdAt: z.iso.datetime({ offset: true }),
});
export type StockMoveInput = z.infer<typeof StockMoveInput>;

export const stockRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    /**
     * POST /v1/sync/stock — stock moves from the till's outbox.
     * Idempotent on the move id. A product this store does not have refuses
     * the batch, so the till parks that move and sends the rest.
     */
    app.post('/sync/stock', async (req, reply) => {
      const store = storeId(req, reply);
      const body = z.object({ moves: z.array(StockMoveInput).min(1).max(500) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      const moves = body.data.moves;

      const known = new Set(
        (
          await pool.query<{ id: string }>(`SELECT id FROM products WHERE store_id = $1 AND id = ANY($2)`, [
            store,
            [...new Set(moves.map((m) => m.productId))],
          ])
        ).rows.map((r) => r.id),
      );
      const unknown = moves.find((m) => !known.has(m.productId));
      if (unknown) return reply.code(400).send({ error: `product ${unknown.productId} is not in this store yet` });

      const accepted: string[] = [];
      const duplicates: string[] = [];
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        for (const m of moves) {
          const r = await client.query(
            `INSERT INTO stock_movements (store_id, product_id, quantity, reason, ref_id, client_id, note, staff_name,
                                          unit_cost_cents, created_at, expires_on)
             VALUES ($1,$2,$3,$4,NULL,$5,$6,$7,$8,$9,$10)
             ON CONFLICT (store_id, client_id) WHERE client_id IS NOT NULL DO NOTHING`,
            [store, m.productId, m.quantity, m.reason, m.id, m.note ?? null, m.staffName ?? null,
             m.unitCostCents ?? null, m.createdAt, m.reason === 'receive' && m.quantity > 0 ? (m.expiresOn ?? null) : null],
          );
          (r.rowCount ? accepted : duplicates).push(m.id);
        }
        await client.query('COMMIT');
      } catch (e) {
        await client.query('ROLLBACK').catch(() => {});
        throw e;
      } finally {
        client.release();
      }
      return { accepted, duplicates };
    });

    /**
     * GET /v1/stock — stock on hand for every product in the store with any
     * movement, and the store's default low stock level.
     */
    app.get('/stock', async (req, reply) => {
      const store = storeId(req, reply);
      const [r, s] = await Promise.all([
        pool.query<{ product_id: string; on_hand: string }>(
          `SELECT product_id, sum(quantity) AS on_hand FROM stock_movements WHERE store_id = $1 GROUP BY product_id`,
          [store],
        ),
        pool.query<{ low_stock_default: number }>(`SELECT low_stock_default FROM stores WHERE id = $1`, [store]),
      ]);
      return {
        levels: r.rows.map((x) => ({ productId: x.product_id, onHand: Number(x.on_hand) })),
        lowStockDefault: s.rows[0]?.low_stock_default ?? 5,
      };
    });
  };
