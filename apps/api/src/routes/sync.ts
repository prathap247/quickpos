import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { gstIncluded } from '../core/money.js';
import { storeId } from './store.js';

const int = z.number().int();

const SaleLine = z.object({
  id: z.string().min(1).max(64),
  productId: z.string().min(1).max(64),
  name: z.string().min(1).max(200),
  quantity: int.refine((q) => q !== 0, 'quantity must not be 0'),
  unitPriceCents: int.min(0),
  shelfPriceCents: int.min(0),
  costCents: int.min(0),
  gstFree: z.boolean(),
  originalLineId: z.string().max(64).nullish(),
  /** Why the price differs from the shelf: "Member price", an offer label. */
  priceNote: z.string().max(100).nullish(),
  /** A weighed line: its weight. Quantity is 1 (or -1 on a refund). */
  weightGrams: int.min(1).max(1_000_000).nullish(),
  /** What the line moves in stock when not its own product and quantity: a pack's single, grams. Same sign as quantity. */
  stockProductId: z.string().min(1).max(64).nullish(),
  stockQuantity: int.min(-10_000_000).max(10_000_000).nullish(),
});

const Payment = z.object({
  id: z.string().min(1).max(64),
  tender: z.enum(['cash', 'card', 'transfer', 'ubereats', 'doordash']),
  amountCents: int,
  reference: z.string().max(200).nullish(),
  cardLabel: z.string().max(40).nullish(),
  moto: z.boolean().default(false),
  confirmedManually: z.boolean().default(false),
});

export const SaleInput = z.object({
  id: z.string().min(1).max(64),
  registerId: z.string().min(1).max(64),
  shiftId: z.string().max(64).nullish(),
  originalSaleId: z.string().max(64).nullish(),
  approvedBy: z.string().max(64).nullish(),
  status: z.enum(['completed', 'voided', 'refund']),
  /** The bill number printed on the receipt, counting up per till. */
  number: int.min(0).max(2_000_000_000).nullish(),
  createdAt: z.iso.datetime({ offset: true }),
  // 5c cash rounding (±2c) plus a manual round-off of up to 95c in the customer's favour.
  roundingCents: int.min(-99).max(2).default(0),
  lines: z.array(SaleLine).min(1).max(500),
  payments: z.array(Payment).max(10).default([]),
  memberId: z.string().max(64).nullish(),
  /** The cashier checked ID for an 18+ item. */
  ageVerified: z.boolean().default(false),
  /** Who served the customer, and when the first item went on the bill. */
  staffId: z.string().max(64).nullish(),
  staffName: z.string().max(100).nullish(),
  startedAt: z.iso.datetime({ offset: true }).nullish(),
});
export type SaleInput = z.infer<typeof SaleInput>;

/** Totals are recomputed on the server from the lines, never trusted. */
export function saleTotals(s: SaleInput) {
  const total = s.lines.reduce((a, l) => a + l.unitPriceCents * l.quantity, 0);
  const taxable = s.lines.filter((l) => !l.gstFree).reduce((a, l) => a + l.unitPriceCents * l.quantity, 0);
  return { totalCents: total, gstCents: gstIncluded(taxable) };
}

export const ShiftInput = z.object({
  id: z.string().min(1).max(64),
  staffId: z.string().min(1).max(64),
  staffName: z.string().max(100).nullish(),
  registerId: z.string().min(1).max(64),
  openedAt: z.iso.datetime({ offset: true }),
  closedAt: z.iso.datetime({ offset: true }).nullish(),
  floatCents: int.min(0),
  countedCashCents: int.nullish(),
  expectedCashCents: int.nullish(),
  note: z.string().max(1000).nullish(),
});
export type ShiftInput = z.infer<typeof ShiftInput>;

export const syncRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    /**
     * POST /v1/sync/sales — the register's outbox pushes sales here.
     * Idempotent on sale id: a retry of a sale already received is reported
     * as a duplicate and changes nothing.
     */
    app.post('/sync/sales', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const body = z.object({ sales: z.array(SaleInput).min(1).max(200) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });

      const accepted: string[] = [];
      const duplicates: string[] = [];
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        await client.query(`INSERT INTO stores (id, name) VALUES ($1, $1) ON CONFLICT (id) DO NOTHING`, [store]);
        for (const s of body.data.sales) {
          const t = saleTotals(s);
          const ins = await client.query(
            `INSERT INTO sales (id, store_id, register_id, shift_id, status, total_cents, gst_cents, rounding_cents, created_at,
                                original_sale_id, approved_by, member_id, age_verified, bill_number,
                                staff_id, staff_name, started_at, device_id)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18) ON CONFLICT (id) DO NOTHING`,
            [s.id, store, s.registerId, s.shiftId ?? null, s.status, t.totalCents, t.gstCents, s.roundingCents, s.createdAt,
             s.originalSaleId ?? null, s.approvedBy ?? null, s.memberId ?? null, s.ageVerified, s.number ?? null,
             s.staffId ?? null, s.staffName ?? null, s.startedAt ?? null, req.deviceId || null],
          );
          if (ins.rowCount === 0) {
            duplicates.push(s.id);
            continue;
          }
          for (const l of s.lines) {
            await client.query(
              `INSERT INTO sale_lines (id, sale_id, product_id, name, quantity, unit_price_cents, shelf_price_cents, cost_cents, gst_free,
                                       original_line_id, price_note, weight_grams, stock_product_id, stock_quantity)
               VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)`,
              [l.id, s.id, l.productId, l.name, l.quantity, l.unitPriceCents, l.shelfPriceCents, l.costCents, l.gstFree,
               l.originalLineId ?? null, l.priceNote ?? null, l.weightGrams ?? null, l.stockProductId ?? null,
               l.stockQuantity ?? null],
            );
            if (s.status !== 'voided') {
              // Stock moves only for products this store knows about.
              await client.query(
                `INSERT INTO stock_movements (store_id, product_id, quantity, reason, ref_id)
                 SELECT $1, id, $3, $4, $5 FROM products WHERE id = $2 AND store_id = $1`,
                [store, l.stockProductId ?? l.productId, -(l.stockQuantity ?? l.quantity), s.status === 'refund' ? 'refund' : 'sale', s.id],
              );
            }
          }
          for (const p of s.payments) {
            await client.query(
              `INSERT INTO payments (id, sale_id, tender, amount_cents, in_drawer, reference, card_label, moto, confirmed_manually)
               VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)`,
              [p.id, s.id, p.tender, p.amountCents, p.tender === 'cash', p.reference ?? null,
               p.cardLabel ?? null, p.moto, p.confirmedManually],
            );
          }
          accepted.push(s.id);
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
     * GET /v1/sales/lookup?number=7 — completed bills with this bill number
     * from any till in the store (last 120 days, newest first), so a till
     * can take a return for a bill rung up on another till. Each carries
     * what was already returned per line on other tills (the asking till,
     * excludeRegister, counts its own refunds, including unsent ones).
     */
    app.get('/sales/lookup', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const q = z
        .object({ number: z.coerce.number().int().min(0).max(2_000_000_000), excludeRegister: z.string().max(64).optional() })
        .safeParse(req.query);
      if (!q.success) return reply.code(400).send({ error: 'number is required' });
      const r = await pool.query<{ sale: Record<string, unknown> }>(
        `SELECT json_build_object(
            'id', s.id, 'registerId', s.register_id, 'shiftId', s.shift_id, 'status', s.status, 'number', s.bill_number,
            'memberId', s.member_id, 'ageVerified', s.age_verified, 'staffName', s.staff_name,
            'createdAt', to_char(s.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
            'roundingCents', s.rounding_cents, 'totalCents', s.total_cents, 'gstCents', s.gst_cents,
            'tillName', d.name,
            'lines', (SELECT coalesce(json_agg(json_build_object(
                'id', l.id, 'productId', l.product_id, 'name', l.name, 'quantity', l.quantity,
                'unitPriceCents', l.unit_price_cents, 'shelfPriceCents', l.shelf_price_cents, 'costCents', l.cost_cents,
                'gstFree', l.gst_free, 'priceNote', l.price_note, 'weightGrams', l.weight_grams,
                'stockProductId', l.stock_product_id, 'stockQuantity', l.stock_quantity) ORDER BY l.id), '[]')
              FROM sale_lines l WHERE l.sale_id = s.id),
            'payments', (SELECT coalesce(json_agg(json_build_object(
                'id', p.id, 'tender', p.tender, 'amountCents', p.amount_cents, 'reference', p.reference,
                'cardLabel', p.card_label, 'moto', p.moto, 'confirmedManually', p.confirmed_manually) ORDER BY p.id), '[]')
              FROM payments p WHERE p.sale_id = s.id),
            'returned', (SELECT coalesce(json_object_agg(x.line_id, x.qty), '{}') FROM (
                SELECT rl.original_line_id AS line_id, sum(-rl.quantity)::int AS qty
                  FROM sale_lines rl JOIN sales rs ON rs.id = rl.sale_id
                 WHERE rs.store_id = s.store_id AND rs.status = 'refund' AND rs.original_sale_id = s.id
                   AND rl.original_line_id IS NOT NULL AND rs.register_id IS DISTINCT FROM $3
                 GROUP BY rl.original_line_id) x)
          ) AS sale
           FROM sales s LEFT JOIN devices d ON d.id = s.device_id AND d.store_id = s.store_id
          WHERE s.store_id = $1 AND s.bill_number = $2 AND s.status = 'completed'
            AND s.created_at > now() - interval '120 days'
          ORDER BY s.created_at DESC LIMIT 10`,
        [store, q.data.number, q.data.excludeRegister ?? null],
      );
      return { sales: r.rows.map((x) => x.sale) };
    });

    /**
     * POST /v1/sync/shifts — closed shifts from the register's outbox.
     * Upsert on id, so a resend changes nothing and a later close wins.
     */
    app.post('/sync/shifts', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const body = z.object({ shifts: z.array(ShiftInput).min(1).max(200) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        await client.query(`INSERT INTO stores (id, name) VALUES ($1, $1) ON CONFLICT (id) DO NOTHING`, [store]);
        for (const sh of body.data.shifts) {
          const r = await client.query(
            `INSERT INTO shifts (id, store_id, register_id, staff_id, staff_name, opened_at, closed_at,
                                 float_cents, counted_cash_cents, expected_cash_cents, note)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
             ON CONFLICT (id) DO UPDATE SET closed_at = excluded.closed_at,
               counted_cash_cents = excluded.counted_cash_cents,
               expected_cash_cents = excluded.expected_cash_cents, note = excluded.note
             WHERE shifts.store_id = excluded.store_id`,
            [sh.id, store, sh.registerId, sh.staffId, sh.staffName ?? null, sh.openedAt, sh.closedAt ?? null,
             sh.floatCents, sh.countedCashCents ?? null, sh.expectedCashCents ?? null, sh.note ?? null],
          );
          if (r.rowCount === 0) {
            await client.query('ROLLBACK');
            return reply.code(409).send({ error: `shift ${sh.id} belongs to another store` });
          }
        }
        await client.query('COMMIT');
      } catch (e) {
        await client.query('ROLLBACK').catch(() => {});
        throw e;
      } finally {
        client.release();
      }
      return { accepted: body.data.shifts.map((s) => s.id) };
    });
  };
