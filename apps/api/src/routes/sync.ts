import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { gstIncluded } from '../core/money.js';
import { storeId } from './store.js';

const int = z.number().int();

/** A gift card or store credit code, as the till tidies it. */
export const giftCardCode = z.string().regex(/^[A-Z0-9]{6,32}$/);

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
  /** Selling a gift card (or topping one up): its code. The line's amount goes onto the card. */
  giftCardCode: giftCardCode.nullish(),
});

const Payment = z.object({
  id: z.string().min(1).max(64),
  /** account: pay later. A member's bill goes on their account (+), and paying it off is a bill with no lines and a minus account payment. */
  tender: z.enum(['cash', 'card', 'transfer', 'ubereats', 'doordash', 'giftcard', 'account']),
  amountCents: int,
  reference: z.string().max(200).nullish(),
  cardLabel: z.string().max(40).nullish(),
  moto: z.boolean().default(false),
  confirmedManually: z.boolean().default(false),
  /** EFTPOS cash out: a cash payment of minus the cash handed over, beside the card payment that includes it. */
  cashOut: z.boolean().default(false),
});

export const SaleInput = z
  .object({
  id: z.string().min(1).max(64),
  registerId: z.string().min(1).max(64),
  shiftId: z.string().max(64).nullish(),
  originalSaleId: z.string().max(64).nullish(),
  approvedBy: z.string().max(64).nullish(),
  status: z.enum(['completed', 'voided', 'refund']),
  /** The bill number printed on the receipt, counting up per till. */
  number: int.min(0).max(2_000_000_000).nullish(),
  lane: int.min(0).max(99).nullish(),
  createdAt: z.iso.datetime({ offset: true }),
  // 5c cash rounding (±2c) plus a manual round-off of up to 95c in the customer's favour.
  roundingCents: int.min(-99).max(2).default(0),
  lines: z.array(SaleLine).max(500),
  payments: z.array(Payment).max(10).default([]),
  memberId: z.string().max(64).nullish(),
  /** The cashier checked ID for an 18+ item. */
  ageVerified: z.boolean().default(false),
  /** Who served the customer, and when the first item went on the bill. */
  staffId: z.string().max(64).nullish(),
  staffName: z.string().max(100).nullish(),
  startedAt: z.iso.datetime({ offset: true }).nullish(),
  /** How 18+ was checked: photo ID, or clearly over 25. */
  ageCheck: z.enum(['id', 'over25']).nullish(),
  /** Random key in the customer's receipt link. */
  receiptKey: z.string().regex(/^[a-z0-9]{12,32}$/).nullish(),
  /** A note on the whole bill, printed on the receipt. */
  note: z.string().trim().max(500).nullish(),
  /** A discount on the whole bill, already spread over the lines' prices (for reports). */
  discountCents: int.min(0).max(100_000_000).default(0),
})
  .refine((s) => s.lines.length > 0 || s.payments.some((p) => p.tender === 'account'), 'a bill needs at least one line')
  .refine((s) => !s.payments.some((p) => p.tender === 'account') || !!s.memberId, 'pay later needs a member');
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

/** Puts money on (+) or takes it off (-) a gift card, creating the card the first time. Idempotent on [id]. */
async function giftCardMove(
  client: pg.PoolClient, store: string, code: string, id: string, amountCents: number, saleId: string, at: string,
) {
  await client.query(`INSERT INTO gift_cards (store_id, code) VALUES ($1, $2) ON CONFLICT DO NOTHING`, [store, code]);
  await client.query(
    `INSERT INTO gift_card_moves (id, store_id, code, amount_cents, sale_id, created_at)
     VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT (id) DO NOTHING`,
    [id, store, code, amountCents, saleId, at],
  );
}

const AgeRefusalInput = z.object({
  id: z.string().min(1).max(64),
  registerId: z.string().min(1).max(64),
  item: z.string().trim().min(1).max(200),
  staffName: z.string().max(100).nullish(),
  createdAt: z.iso.datetime({ offset: true }),
});

const DrawerOpenInput = z.object({
  id: z.string().min(1).max(64),
  registerId: z.string().min(1).max(64),
  reason: z.string().trim().min(1).max(200),
  staffName: z.string().max(100).nullish(),
  createdAt: z.iso.datetime({ offset: true }),
});

/** What a member owes on pay later, in cents (0 when nothing). */
export async function owedBy(pool: pg.Pool, store: string, memberId: string): Promise<number> {
  const r = await pool.query<{ owed: string }>(
    `SELECT coalesce(sum(p.amount_cents), 0) AS owed
       FROM payments p JOIN sales s ON s.id = p.sale_id
      WHERE s.store_id = $1 AND s.member_id = $2 AND p.tender = 'account'`,
    [store, memberId],
  );
  return Number(r.rows[0]?.owed ?? 0);
}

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
                                staff_id, staff_name, started_at, device_id, age_check, receipt_key, note, discount_cents, lane)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21,$22,$23) ON CONFLICT (id) DO NOTHING`,
            [s.id, store, s.registerId, s.shiftId ?? null, s.status, t.totalCents, t.gstCents, s.roundingCents, s.createdAt,
             s.originalSaleId ?? null, s.approvedBy ?? null, s.memberId ?? null, s.ageVerified, s.number ?? null,
             s.staffId ?? null, s.staffName ?? null, s.startedAt ?? null, req.deviceId || null,
             s.ageVerified ? (s.ageCheck ?? null) : null, s.receiptKey ?? null, s.note || null, s.discountCents, s.lane || null],
          );
          if (ins.rowCount === 0) {
            duplicates.push(s.id);
            continue;
          }
          for (const l of s.lines) {
            await client.query(
              `INSERT INTO sale_lines (id, sale_id, product_id, name, quantity, unit_price_cents, shelf_price_cents, cost_cents, gst_free,
                                       original_line_id, price_note, weight_grams, stock_product_id, stock_quantity,
                                       gift_card_code)
               VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15)`,
              [l.id, s.id, l.productId, l.name, l.quantity, l.unitPriceCents, l.shelfPriceCents, l.costCents, l.gstFree,
               l.originalLineId ?? null, l.priceNote ?? null, l.weightGrams ?? null, l.stockProductId ?? null,
               l.stockQuantity ?? null, l.giftCardCode ?? null],
            );
            if (l.giftCardCode && s.status === 'completed') {
              await giftCardMove(client, store, l.giftCardCode, l.id, l.unitPriceCents * l.quantity, s.id, s.createdAt);
            }
            // Department keys and gift cards keep no stock (the till sends 0).
            if (s.status !== 'voided' && (l.stockQuantity ?? l.quantity) !== 0) {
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
              `INSERT INTO payments (id, sale_id, tender, amount_cents, in_drawer, reference, card_label, moto, confirmed_manually,
                                     cash_out)
               VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)`,
              [p.id, s.id, p.tender, p.amountCents, p.tender === 'cash', p.reference ?? null,
               p.cardLabel ?? null, p.moto, p.confirmedManually, p.tender === 'cash' && p.cashOut],
            );
            // Spending takes money off the card; a refund to store credit puts it on (its amount is negative).
            if (p.tender === 'giftcard' && p.reference) {
              const code = giftCardCode.safeParse(p.reference);
              if (code.success) await giftCardMove(client, store, code.data, p.id, -p.amountCents, s.id, s.createdAt);
            }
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
            'id', s.id, 'registerId', s.register_id, 'shiftId', s.shift_id, 'status', s.status, 'number', s.bill_number, 'lane', s.lane,
            'memberId', s.member_id, 'ageVerified', s.age_verified, 'ageCheck', s.age_check, 'staffName', s.staff_name,
            'createdAt', to_char(s.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),
            'roundingCents', s.rounding_cents, 'totalCents', s.total_cents, 'gstCents', s.gst_cents,
            'tillName', d.name,
            'lines', (SELECT coalesce(json_agg(json_build_object(
                'id', l.id, 'productId', l.product_id, 'name', l.name, 'quantity', l.quantity,
                'unitPriceCents', l.unit_price_cents, 'shelfPriceCents', l.shelf_price_cents, 'costCents', l.cost_cents,
                'gstFree', l.gst_free, 'priceNote', l.price_note, 'weightGrams', l.weight_grams,
                'stockProductId', l.stock_product_id, 'stockQuantity', l.stock_quantity,
                'giftCardCode', l.gift_card_code) ORDER BY l.id), '[]')
              FROM sale_lines l WHERE l.sale_id = s.id),
            'payments', (SELECT coalesce(json_agg(json_build_object(
                'id', p.id, 'tender', p.tender, 'amountCents', p.amount_cents, 'reference', p.reference,
                'cardLabel', p.card_label, 'moto', p.moto, 'confirmedManually', p.confirmed_manually,
                'cashOut', p.cash_out) ORDER BY p.id), '[]')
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
     * POST /v1/sync/refusals — 18+ sales refused at the till (liquor licence records).
     * Idempotent on id.
     */
    app.post('/sync/refusals', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const body = z.object({ refusals: z.array(AgeRefusalInput).min(1).max(200) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      for (const r of body.data.refusals) {
        await pool.query(
          `INSERT INTO age_refusals (id, store_id, register_id, item, staff_name, created_at)
           VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT (id) DO NOTHING`,
          [r.id, store, r.registerId, r.item, r.staffName ?? null, r.createdAt],
        );
      }
      return { accepted: body.data.refusals.map((r) => r.id) };
    });

    /**
     * POST /v1/sync/drawer-opens — the drawer opened with no sale, and why.
     * Idempotent on id.
     */
    app.post('/sync/drawer-opens', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const body = z.object({ opens: z.array(DrawerOpenInput).min(1).max(200) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      for (const d of body.data.opens) {
        await pool.query(
          `INSERT INTO drawer_opens (id, store_id, register_id, reason, staff_name, created_at)
           VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT (id) DO NOTHING`,
          [d.id, store, d.registerId, d.reason, d.staffName ?? null, d.createdAt],
        );
      }
      return { accepted: body.data.opens.map((d) => d.id) };
    });

    /** GET /v1/members/:id/account — what the member owes on pay later. */
    app.get('/members/:id/account', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const id = z.string().min(1).max(64).safeParse((req.params as { id: string }).id);
      if (!id.success) return reply.code(400).send({ error: 'bad member id' });
      return { memberId: id.data, owedCents: await owedBy(pool, store, id.data) };
    });

    /**
     * GET /v1/giftcards/:code — the balance on a gift card or store credit.
     * exists is false for a code this store never issued.
     */
    app.get('/giftcards/:code', async (req, reply) => {
      const store = storeId(req, reply);
      if (!store) return;
      const code = giftCardCode.safeParse((req.params as { code: string }).code.toUpperCase());
      if (!code.success) return reply.code(400).send({ error: 'Not a gift card code' });
      const r = await pool.query<{ exists: boolean; balance: string }>(
        `SELECT EXISTS (SELECT 1 FROM gift_cards WHERE store_id = $1 AND code = $2) AS exists,
                COALESCE((SELECT sum(amount_cents) FROM gift_card_moves WHERE store_id = $1 AND code = $2), 0) AS balance`,
        [store, code.data],
      );
      const row = r.rows[0]!;
      return { code: code.data, exists: row.exists, balanceCents: Number(row.balance) };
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
