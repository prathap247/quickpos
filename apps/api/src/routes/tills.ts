import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { inTransaction } from '../db/pool.js';
import { receiveOrder } from '../owner/orders.js';
import { storeId } from './store.js';

/**
 * Settings the owner sets once on the owner site for every till: store
 * details on the receipt and how the tills behave. Tills pull them on sync.
 * Missing keys leave the till's own value alone.
 */
export const TillSettings = z.object({
  name: z.string().trim().min(1).max(100).optional(),
  abn: z.string().trim().max(20).optional(),
  address: z.string().trim().max(200).nullish(),
  phone: z.string().trim().max(40).nullish(),
  footer: z.string().trim().max(200).optional(),
  printReceipts: z.enum(['always', 'ask']).optional(),
  drawerOpenOn: z.enum(['pay', 'complete']).optional(),
  autoLockMinutes: z.union([z.literal(0), z.literal(2), z.literal(5), z.literal(10)]).optional(),
  cashOutMaxCents: z.union([z.literal(0), z.literal(10000), z.literal(20000), z.literal(50000)]).optional(),
  scaleLabel: z.enum(['price', 'weight']).optional(),
});
export type TillSettings = z.infer<typeof TillSettings>;

const ReceiveInput = z.object({
  /** Units received per order line id; a line left out was not delivered. */
  lines: z.array(z.object({
    lineId: z.coerce.string().max(30),
    quantity: z.number().int().min(0).max(100_000),
    /** Best-before date on the delivered stock (YYYY-MM-DD). */
    expiresOn: z.iso.date().nullish(),
  })).max(500),
  staffName: z.string().trim().max(100).nullish(),
});

/** Till endpoints for owner-site settings and receiving purchase orders by scanning. */
export const tillRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    /** GET /v1/store/till-settings — what the owner set for every till, and when. */
    app.get('/store/till-settings', async (req, reply) => {
      const store = storeId(req, reply);
      const r = await pool.query<{ till_settings: unknown; at: string | null }>(
        `SELECT till_settings, to_char(till_settings_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"') AS at
           FROM stores WHERE id = $1`,
        [store],
      );
      const row = r.rows[0];
      const parsed = TillSettings.safeParse(row?.till_settings ?? {});
      return { settings: row?.at && parsed.success ? parsed.data : null, updatedAt: row?.at ?? null };
    });

    /** GET /v1/orders/open — purchase orders waiting for their delivery, with barcodes to scan. */
    app.get('/orders/open', async (req, reply) => {
      const store = storeId(req, reply);
      const r = await pool.query(
        `SELECT o.id, o.number, s.name AS supplier, to_char(o.ordered_at, 'YYYY-MM-DD') AS "orderedOn",
                (SELECT coalesce(json_agg(json_build_object(
                    'lineId', l.id::text, 'productId', l.product_id, 'name', p.name, 'quantity', l.quantity,
                    'unitCostCents', l.unit_cost_cents,
                    'barcodes', (SELECT coalesce(json_agg(b.code), '[]') FROM barcodes b WHERE b.product_id = p.id))
                  ORDER BY p.name), '[]')
                   FROM purchase_order_lines l JOIN products p ON p.id = l.product_id WHERE l.order_id = o.id) AS lines
           FROM purchase_orders o JOIN suppliers s ON s.id = o.supplier_id
          WHERE o.store_id = $1 AND o.status = 'ordered'
          ORDER BY o.number DESC LIMIT 50`,
        [store],
      );
      return { orders: r.rows };
    });

    /** POST /v1/orders/:id/receive — the delivery as scanned at the till. Once only. */
    app.post('/orders/:id/receive', async (req, reply) => {
      const store = storeId(req, reply);
      const { id } = req.params as { id: string };
      const body = ReceiveInput.safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      const got = new Map(body.data.lines.map((l) => [l.lineId, l]));
      const done = await inTransaction(pool, (client) =>
        receiveOrder(client, store, id, (l) => ({
          qty: got.get(String(l.id))?.quantity ?? 0,
          cost: l.unit_cost_cents,
          expiresOn: got.get(String(l.id))?.expiresOn ?? null,
        }),
          body.data.staffName || 'Till'),
      );
      if (!done) return reply.code(409).send({ error: 'This order was already received or cancelled.' });
      return { received: true };
    });
  };
