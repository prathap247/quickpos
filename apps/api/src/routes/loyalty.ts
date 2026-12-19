import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { costFloorCents } from '../core/money.js';
import { storeId } from './store.js';

const id = z.string().min(1).max(64);
const when = z.iso.datetime({ offset: true });
const int = z.number().int();

export const MemberInput = z.object({
  id,
  name: z.string().trim().min(1).max(100),
  phone: z.string().trim().max(30).nullish(),
  email: z.string().trim().max(200).nullish(),
  cardCode: z.string().trim().max(64).nullish(),
  active: z.boolean().default(true),
  /** Member discount off the shelf price, basis points (1000 = 10%), at most 50%. */
  discountBp: int.min(0).max(5000).default(0),
});
export type MemberInput = z.infer<typeof MemberInput>;

export const OfferInput = z.object({
  id,
  productId: id,
  priceCents: int.min(0).max(100_000_000),
  /** A name for staff; may be empty. */
  label: z.string().trim().max(60).default(''),
  /** Print the label on the customer's receipt. */
  showOnReceipt: z.boolean().default(false),
  membersOnly: z.boolean().default(false),
  startsAt: when.nullish(),
  endsAt: when.nullish(),
  active: z.boolean().default(true),
  /** Multi-buy: this many items, in any mix of [productIds], for priceCents. 1 = a plain offer. */
  buyQuantity: int.min(1).max(99).default(1),
  productIds: z.array(id).max(200).default([]),
});
export type OfferInput = z.infer<typeof OfferInput>;

export const SettlementInput = z.object({
  id,
  registerId: id,
  tradingDay: z.iso.date(),
  salesCents: int,
  byTender: z.partialRecord(z.enum(['cash', 'card', 'transfer', 'ubereats', 'doordash']), int),
  floatCents: int.min(0),
  expectedCashCents: int,
  countedCashCents: int.min(0),
  cardSystemCents: int,
  cardTerminalCents: int.nullish(),
  manualCardCount: int.min(0).default(0),
  staffName: z.string().max(100).nullish(),
  note: z.string().max(1000).nullish(),
  createdAt: when,
});

const digits = (s: string | null | undefined) => (s ? s.replace(/[^0-9]/g, '') || null : null);
const blank = (s: string | null | undefined) => (s && s.trim() ? s.trim() : null);

/** Saves a member inside the caller's transaction. Returns an error or null. */
export async function saveMember(client: pg.PoolClient, store: string, m: MemberInput): Promise<string | null> {
  const owner = await client.query<{ store_id: string }>('SELECT store_id FROM members WHERE id = $1', [m.id]);
  if (owner.rows[0] && owner.rows[0].store_id !== store) return `member ${m.id} belongs to another store`;
  const card = blank(m.cardCode);
  if (card) {
    const taken = await client.query('SELECT 1 FROM members WHERE store_id = $1 AND card_code = $2 AND id <> $3', [
      store,
      card,
      m.id,
    ]);
    if (taken.rowCount) return `member card ${card} is already used`;
  }
  await client.query(
    `INSERT INTO members (id, store_id, name, phone, phone_digits, email, card_code, active, discount_bp, updated_at)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9, clock_timestamp())
     ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, phone = EXCLUDED.phone, phone_digits = EXCLUDED.phone_digits,
       email = EXCLUDED.email, card_code = EXCLUDED.card_code, active = EXCLUDED.active,
       discount_bp = EXCLUDED.discount_bp, updated_at = clock_timestamp()`,
    [m.id, store, m.name, blank(m.phone), digits(m.phone), blank(m.email), card, m.active, m.discountBp],
  );
  return null;
}

/**
 * Saves an offer inside the caller's transaction, raising a price below
 * cost to cost. Returns an error or null.
 */
export async function saveOffer(client: pg.PoolClient, store: string, o: OfferInput): Promise<string | null> {
  const ids = [...new Set([o.productId, ...(o.buyQuantity > 1 ? o.productIds : [])])];
  const p = await client.query<{ cost_cents: string; gst_free: boolean }>(
    'SELECT cost_cents, gst_free FROM products WHERE id = ANY($1) AND store_id = $2',
    [ids, store],
  );
  if (p.rows.length !== ids.length) return `a product on offer ${o.id} is not in this store yet`;
  const owner = await client.query<{ store_id: string }>('SELECT store_id FROM offers WHERE id = $1', [o.id]);
  if (owner.rows[0] && owner.rows[0].store_id !== store) return `offer ${o.id} belongs to another store`;
  if (o.startsAt && o.endsAt && o.endsAt <= o.startsAt) return 'the offer must end after it starts';
  // A multi-buy is floored at the cheapest set; the till also floors each set it sells.
  const floor = o.buyQuantity * Math.min(...p.rows.map((r) => costFloorCents(Number(r.cost_cents), r.gst_free)));
  await client.query(
    `INSERT INTO offers (id, store_id, product_id, price_cents, label, members_only, starts_at, ends_at, active,
                         buy_quantity, product_ids, show_on_receipt, updated_at)
     VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12, clock_timestamp())
     ON CONFLICT (id) DO UPDATE SET product_id = EXCLUDED.product_id, price_cents = EXCLUDED.price_cents,
       label = EXCLUDED.label, members_only = EXCLUDED.members_only, starts_at = EXCLUDED.starts_at,
       ends_at = EXCLUDED.ends_at, active = EXCLUDED.active, buy_quantity = EXCLUDED.buy_quantity,
       product_ids = EXCLUDED.product_ids, show_on_receipt = EXCLUDED.show_on_receipt, updated_at = clock_timestamp()`,
    [o.id, store, o.productId, Math.max(o.priceCents, floor), o.label, o.membersOnly, o.startsAt ?? null,
     o.endsAt ?? null, o.active, o.buyQuantity, o.buyQuantity > 1 ? ids : [], o.showOnReceipt],
  );
  return null;
}

/** Runs [save] for each item in one transaction; the first error refuses the batch. */
async function batch<T>(
  pool: pg.Pool,
  store: string,
  items: T[],
  save: (c: pg.PoolClient, store: string, item: T) => Promise<string | null>,
): Promise<string | null> {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    for (const item of items) {
      const err = await save(client, store, item);
      if (err) {
        await client.query('ROLLBACK');
        return err;
      }
    }
    await client.query('COMMIT');
    return null;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

const ts = (col: string) => `to_char(${col} AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')`;
const PullQuery = z.object({
  since: when.optional(),
  limit: z.coerce.number().int().min(1).max(1000).default(500),
});

export const loyaltyRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    /** PUT /v1/members — members signed up at a till. */
    app.put('/members', async (req, reply) => {
      const body = z.object({ members: z.array(MemberInput).min(1).max(500) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      const err = await batch(pool, storeId(req, reply), body.data.members, saveMember);
      return err ? reply.code(400).send({ error: err }) : { saved: body.data.members.length };
    });

    /** GET /v1/members?since — changes for the till's copy of the member list. */
    app.get('/members', async (req, reply) => {
      const q = PullQuery.safeParse(req.query);
      if (!q.success) return reply.code(400).send({ error: z.prettifyError(q.error) });
      const { rows } = await pool.query(
        `SELECT id, name, phone, email, card_code, active, discount_bp, updated_at, ${ts('updated_at')} AS cursor FROM members
         WHERE store_id = $1 AND ($2::timestamptz IS NULL OR updated_at > $2) ORDER BY updated_at, id LIMIT $3`,
        [storeId(req, reply), q.data.since ?? null, q.data.limit],
      );
      return {
        members: rows.map((r) => ({
          id: r.id,
          name: r.name,
          phone: r.phone,
          email: r.email,
          cardCode: r.card_code,
          active: r.active,
          discountBp: r.discount_bp,
          updatedAt: r.updated_at.toISOString(),
        })),
        cursor: rows.at(-1)?.cursor ?? q.data.since ?? null,
      };
    });

    /** PUT /v1/offers — offers made on a till. A price below cost is raised to cost. */
    app.put('/offers', async (req, reply) => {
      const body = z.object({ offers: z.array(OfferInput).min(1).max(500) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      const err = await batch(pool, storeId(req, reply), body.data.offers, saveOffer);
      return err ? reply.code(400).send({ error: err }) : { saved: body.data.offers.length };
    });

    /** GET /v1/offers?since — offer changes, including ended ones so tills drop them. */
    app.get('/offers', async (req, reply) => {
      const q = PullQuery.safeParse(req.query);
      if (!q.success) return reply.code(400).send({ error: z.prettifyError(q.error) });
      const { rows } = await pool.query(
        `SELECT o.*, ${ts('o.updated_at')} AS cursor FROM offers o
         WHERE o.store_id = $1 AND ($2::timestamptz IS NULL OR o.updated_at > $2) ORDER BY o.updated_at, o.id LIMIT $3`,
        [storeId(req, reply), q.data.since ?? null, q.data.limit],
      );
      return {
        offers: rows.map((r) => ({
          id: r.id,
          productId: r.product_id,
          priceCents: Number(r.price_cents),
          label: r.label,
          membersOnly: r.members_only,
          showOnReceipt: r.show_on_receipt,
          startsAt: r.starts_at?.toISOString() ?? null,
          endsAt: r.ends_at?.toISOString() ?? null,
          active: r.active,
          buyQuantity: r.buy_quantity,
          productIds: r.product_ids,
          updatedAt: r.updated_at.toISOString(),
        })),
        cursor: rows.at(-1)?.cursor ?? q.data.since ?? null,
      };
    });

    /** POST /v1/sync/settlements — end-of-day settlements. Idempotent on id. */
    app.post('/sync/settlements', async (req, reply) => {
      const body = z.object({ settlements: z.array(SettlementInput).min(1).max(100) }).safeParse(req.body);
      if (!body.success) return reply.code(400).send({ error: z.prettifyError(body.error) });
      const store = storeId(req, reply);
      for (const s of body.data.settlements) {
        await pool.query(
          `INSERT INTO settlements (id, store_id, register_id, trading_day, sales_cents, by_tender, float_cents,
             expected_cash_cents, counted_cash_cents, card_system_cents, card_terminal_cents, manual_card_count,
             staff_name, note, created_at)
           VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15) ON CONFLICT (id) DO NOTHING`,
          [s.id, store, s.registerId, s.tradingDay, s.salesCents, JSON.stringify(s.byTender), s.floatCents,
           s.expectedCashCents, s.countedCashCents, s.cardSystemCents, s.cardTerminalCents ?? null, s.manualCardCount,
           s.staffName ?? null, s.note ?? null, s.createdAt],
        );
      }
      return { saved: body.data.settlements.length };
    });
  };
