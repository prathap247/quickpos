import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { costFloorCents } from '../core/money.js';
import { saveOffer } from '../routes/loyalty.js';
import { inTransaction } from '../db/pool.js';
import { esc, money, notice, parseMoney, plain } from './html.js';
import { guard, shell } from './backoffice.js';
import type { Owner } from './routes.js';

type Form = Record<string, string | undefined>;

/** Batches whose date passed longer ago than this stop counting. */
const KEEP_EXPIRED_DAYS = 60;

/**
 * One delivery with a best-before date, and how much of it is still on the
 * shelf. Sales do not say which batch a unit came from (they share a
 * barcode), so stock is taken oldest first: the units on hand are given to
 * the batches with the latest dates first, and the oldest batch gets what
 * is left. Adjustments and counts move the total, so they fall out the same
 * way.
 */
export interface Batch {
  moveId: string;
  productId: string;
  name: string;
  received: number;
  left: number;
  /** YYYY-MM-DD. */
  expiresOn: string;
  /** Days from today in the shop's time zone: 0 today, negative once passed. */
  daysLeft: number;
  priceCents: number;
  costCents: number;
  gstFree: boolean;
  /** A running single-item offer for this product (not members only). */
  offerCents: number | null;
}

/** "Best before" as a YYYY-MM-DD string, or undefined when blank or not a date. */
export function parseExpiry(v: unknown): string | undefined {
  const t = String(v ?? '').trim();
  if (!/^\d{4}-\d{2}-\d{2}$/.test(t)) return undefined;
  const d = new Date(`${t}T00:00:00Z`);
  if (Number.isNaN(d.getTime()) || d.toISOString().slice(0, 10) !== t) return undefined;
  const y = d.getUTCFullYear();
  return y >= 2000 && y <= 2100 ? t : undefined;
}

/** Gives [onHand] to [batches] newest date first; returns units left per batch. */
export function allocateOldestFirst<T extends { received: number; expiresOn: string; receivedAt: string }>(
  onHand: number,
  batches: T[],
): (T & { left: number })[] {
  const newestFirst = [...batches].sort((a, b) =>
    a.expiresOn === b.expiresOn ? b.receivedAt.localeCompare(a.receivedAt) : b.expiresOn.localeCompare(a.expiresOn),
  );
  let rest = Math.max(0, onHand);
  return newestFirst.map((b) => {
    const left = Math.min(b.received, rest);
    rest -= left;
    return { ...b, left };
  });
}

/** Every batch with stock left, soonest date first. */
export async function batches(pool: pg.Pool | pg.PoolClient, storeId: string, tz: string, productId?: string): Promise<Batch[]> {
  const { rows } = await pool.query<{
    id: string; product_id: string; name: string; quantity: number; expires_on: string; received_at: string; days: number;
    price_cents: string; cost_cents: string; gst_free: boolean; on_hand: string; offer: string | null;
  }>(
    `WITH today AS (SELECT (now() AT TIME ZONE $2)::date AS d)
     SELECT m.id::text, m.product_id, p.name, m.quantity, to_char(m.expires_on, 'YYYY-MM-DD') AS expires_on,
            to_char(m.created_at, 'YYYY-MM-DD"T"HH24:MI:SS.US') AS received_at, (m.expires_on - today.d) AS days,
            p.price_cents, p.cost_cents, p.gst_free,
            (SELECT coalesce(sum(x.quantity), 0) FROM stock_movements x WHERE x.store_id = m.store_id AND x.product_id = m.product_id) AS on_hand,
            (SELECT min(o.price_cents) FROM offers o WHERE o.store_id = m.store_id AND o.product_id = m.product_id AND o.active
                AND o.buy_quantity = 1 AND NOT o.members_only AND (o.starts_at IS NULL OR o.starts_at <= now())
                AND (o.ends_at IS NULL OR o.ends_at > now())) AS offer
       FROM stock_movements m CROSS JOIN today JOIN products p ON p.id = m.product_id
      WHERE m.store_id = $1 AND m.reason = 'receive' AND m.quantity > 0 AND m.expires_on IS NOT NULL
        AND m.batch_cleared_at IS NULL AND m.expires_on >= today.d - $3::int AND p.active
        AND ($4::text IS NULL OR m.product_id = $4)
      LIMIT 5000`,
    [storeId, tz, KEEP_EXPIRED_DAYS, productId ?? null],
  );
  const byProduct = new Map<string, typeof rows>();
  for (const r of rows) byProduct.set(r.product_id, [...(byProduct.get(r.product_id) ?? []), r]);
  const out: Batch[] = [];
  for (const list of byProduct.values()) {
    const onHand = Number(list[0]!.on_hand);
    const given = allocateOldestFirst(
      onHand,
      list.map((r) => ({ ...r, received: r.quantity, expiresOn: r.expires_on, receivedAt: r.received_at })),
    );
    for (const b of given) {
      if (b.left <= 0) continue;
      out.push({
        moveId: b.id, productId: b.product_id, name: b.name, received: b.received, left: b.left, expiresOn: b.expiresOn,
        daysLeft: Number(b.days), priceCents: Number(b.price_cents), costCents: Number(b.cost_cents), gstFree: b.gst_free,
        offerCents: b.offer == null ? null : Number(b.offer),
      });
    }
  }
  return out.sort((a, b) => a.expiresOn.localeCompare(b.expiresOn) || a.name.localeCompare(b.name));
}

/** The store's warning window in days. */
export async function expiryWarnDays(pool: pg.Pool | pg.PoolClient, storeId: string): Promise<number> {
  return (await pool.query<{ d: number }>(`SELECT expiry_warn_days AS d FROM stores WHERE id = $1`, [storeId])).rows[0]?.d ?? 3;
}

/** A markdown price: about 30% off, to the 10c, never below cost. Null when cost leaves no room. */
export function markdownCents(b: Pick<Batch, 'priceCents' | 'costCents' | 'gstFree'>): number | null {
  const floor = costFloorCents(b.costCents, b.gstFree);
  const price = Math.max(floor, Math.round((b.priceCents * 0.7) / 10) * 10);
  return price < b.priceCents ? price : null;
}

export const daysText = (d: number) =>
  d < -1 ? `${-d} days past` : d === -1 ? '1 day past' : d === 0 ? 'today' : d === 1 ? 'tomorrow' : `in ${d} days`;

const dateText = (iso: string) =>
  new Date(`${iso}T00:00:00Z`).toLocaleDateString('en-AU', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'UTC' });

export const expiryRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    async function expiryPage(o: Owner, saved?: string, error?: string) {
      const [list, warn] = await Promise.all([batches(pool, o.storeId, o.tz), expiryWarnDays(pool, o.storeId)]);
      const row = (b: Batch) => {
        const md = markdownCents(b);
        const cls = b.daysLeft < 0 ? 'bad' : b.daysLeft <= warn ? 'warn' : '';
        const act = (path: string, inner: string) =>
          `<form method="post" action="/owner/expiry/${encodeURIComponent(b.moveId)}/${path}">${inner}</form>`;
        return `<li class="${cls}"><div class="batch-head"><div><a href="/owner/stock/item?id=${encodeURIComponent(b.productId)}"><b>${esc(b.name)}</b></a>
            <div class="mute small">${money(b.priceCents)}${b.offerCents != null ? ` · on offer at ${money(b.offerCents)}` : ''}</div></div>
          <div class="batch-date"><b class="${cls}">${esc(dateText(b.expiresOn))}</b><div class="small ${cls}">${esc(daysText(b.daysLeft))}</div></div>
          <div class="batch-left"><b>${esc(b.left)}</b><div class="mute small">left of ${esc(b.received)}</div></div></div>
          <div class="batch-do">${
            b.daysLeft >= 0 && b.offerCents == null && md != null
              ? act('markdown', `<input name="price" inputmode="decimal" value="${esc(plain(md))}" style="width:80px" aria-label="Markdown price">
                  <button type="submit">Mark down</button>`)
              : ''
          }${act('out', `<input name="quantity" type="number" min="0" max="${esc(b.left)}" value="${esc(b.left)}" style="width:70px" aria-label="Thrown out">
                  <button class="danger" type="submit">Thrown out</button>`)}${act('gone', `<button class="ghost" type="submit">None left</button>`)}</div></li>`;
      };
      const soon = list.filter((b) => b.daysLeft <= warn);
      const later = list.filter((b) => b.daysLeft > warn);
      const table = (rows: Batch[]) =>
        `<ul class="batches">${rows.map(row).join('')}</ul>`;
      return shell(
        o,
        'stock',
        'Best-before dates',
        `${notice(saved)}${notice(error, true)}
        <section class="card"><h2>Expiring within ${esc(warn)} days (${soon.length}) <a class="small" href="/owner/stock">Stock</a></h2>
          ${soon.length ? table(soon) : '<p class="ok" style="margin:0">Nothing expiring soon.</p>'}
          <p class="mute small" style="margin:10px 0 0"><b>Mark down</b> puts the product on offer until its best-before date (never below cost); tills get it at their next sync.
          <b>Thrown out</b> takes the units off stock. <b>None left</b> means the shelf is empty of this date (sold), so it stops showing.</p>
        </section>
        ${later.length ? `<section class="card"><h2>Coming up (${later.length})</h2>${table(later)}</section>` : ''}
        <section class="card"><h2>How it works</h2>
          <p style="margin-top:0">When a delivery is received (on a till, on a supplier order, or here), enter the best-before date if the product has one. Each delivery keeps its own date.
          Sales count oldest date first, the way shelves are rotated, so "Left" shows what should still be there. If a shelf says otherwise, use Thrown out or None left.</p>
          <form method="post" action="/owner/expiry/settings" class="row">
            <label for="warn">Warn me</label>
            <input id="warn" name="warnDays" type="number" min="0" max="60" value="${esc(warn)}" required style="width:80px">
            <span>days before the best-before date</span> <button type="submit">Save</button>
          </form>
        </section>`,
      );
    }

    app.get('/owner/expiry', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      return expiryPage(o, (req.query as Form).saved);
    });

    app.post('/owner/expiry/settings', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const d = z.coerce.number().int().min(0).max(60).safeParse((req.body as Form)?.warnDays);
      if (!d.success) return expiryPage(o, undefined, 'Enter a number of days from 0 to 60.');
      await pool.query(`UPDATE stores SET expiry_warn_days = $2 WHERE id = $1`, [o.storeId, d.data]);
      return reply.redirect(`/owner/expiry?saved=${encodeURIComponent('Saved.')}`, 303);
    });

    /** The batch if it is this store's and still counted; with what is left. */
    async function batchFor(o: Owner, moveId: string): Promise<Batch | undefined> {
      const m = await pool.query<{ product_id: string }>(
        `SELECT product_id FROM stock_movements WHERE id = $1 AND store_id = $2 AND expires_on IS NOT NULL AND batch_cleared_at IS NULL`,
        [/^\d{1,18}$/.test(moveId) ? moveId : '0', o.storeId],
      );
      if (!m.rows[0]) return undefined;
      return (await batches(pool, o.storeId, o.tz, m.rows[0].product_id)).find((b) => b.moveId === moveId);
    }

    app.post('/owner/expiry/:id/markdown', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const b = await batchFor(o, (req.params as { id: string }).id);
      if (!b) return reply.redirect('/owner/expiry', 303);
      const price = parseMoney((req.body as Form)?.price);
      if (price === undefined) return expiryPage(o, undefined, 'Enter the markdown price as dollars, like 2.50.');
      if (price >= b.priceCents) return expiryPage(o, undefined, `A markdown must be cheaper than ${money(b.priceCents)}.`);
      // Runs until the end of the best-before day, shop time.
      const ends = (await pool.query<{ t: Date }>(`SELECT (($1::date + 1)::timestamp AT TIME ZONE $2) AS t`, [b.expiresOn, o.tz])).rows[0]!.t;
      const err = await inTransaction(
        pool,
        (c) =>
          saveOffer(c, o.storeId, {
            id: randomUUID(), productId: b.productId, priceCents: price, label: 'Clearance', showOnReceipt: false,
            membersOnly: false, startsAt: null, endsAt: ends.toISOString(), active: true, buyQuantity: 1, productIds: [],
          }),
        (e) => !e,
      );
      if (err) return expiryPage(o, undefined, err);
      const floor = costFloorCents(b.costCents, b.gstFree);
      const sells = Math.max(price, floor);
      req.log.info({ storeId: o.storeId, by: o.userId, productId: b.productId }, 'near-expiry markdown');
      return reply.redirect(
        `/owner/expiry?saved=${encodeURIComponent(`${b.name} is ${money(sells)} until ${dateText(b.expiresOn)}${sells > price ? ' (raised to cost)' : ''}. Tills get it at their next sync.`)}`,
        303,
      );
    });

    app.post('/owner/expiry/:id/out', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const b = await batchFor(o, (req.params as { id: string }).id);
      if (!b) return reply.redirect('/owner/expiry', 303);
      const q = z.coerce.number().int().min(0).max(b.left).safeParse((req.body as Form)?.quantity);
      if (!q.success) return expiryPage(o, undefined, `Enter how many were thrown out, from 0 to ${b.left}.`);
      await inTransaction(pool, async (c) => {
        const cleared = await c.query(`UPDATE stock_movements SET batch_cleared_at = now() WHERE id = $1 AND batch_cleared_at IS NULL`, [b.moveId]);
        if (!cleared.rowCount || q.data === 0) return;
        await c.query(
          `INSERT INTO stock_movements (store_id, product_id, quantity, reason, client_id, note, staff_name)
           VALUES ($1, $2, $3, 'adjust', $4, 'Expired', $5)`,
          [o.storeId, b.productId, -q.data, `web-${randomUUID()}`, `${o.name} (owner page)`],
        );
      });
      return reply.redirect(`/owner/expiry?saved=${encodeURIComponent(`${b.name}: ${q.data} taken off stock as expired.`)}`, 303);
    });

    app.post('/owner/expiry/:id/gone', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const b = await batchFor(o, (req.params as { id: string }).id);
      if (!b) return reply.redirect('/owner/expiry', 303);
      await pool.query(`UPDATE stock_movements SET batch_cleared_at = now() WHERE id = $1 AND batch_cleared_at IS NULL`, [b.moveId]);
      return reply.redirect(`/owner/expiry?saved=${encodeURIComponent(`${b.name} (${dateText(b.expiresOn)}) cleared.`)}`, 303);
    });
  };
