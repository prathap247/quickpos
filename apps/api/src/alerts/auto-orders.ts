import type pg from 'pg';
import { stockLevels, type StockLevel, SALES_DAYS } from './stock-levels.js';
import { inTransaction } from '../db/pool.js';

/** Days a delivery usually takes after the order goes in. */
const DELIVERY_DAYS = 2;
/** An order covers sales until the next order's delivery, plus this many days. */
const SAFETY_DAYS = 3;
/** Orders are drafted from this hour, shop time. */
const DRAFT_FROM_HOUR = 5;

export const WEEKDAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] as const;

/** "Mon, Thu" for ISO weekdays [1, 4]. */
export const orderDaysText = (days: number[]) => [...days].sort().map((d) => WEEKDAYS[d - 1]).join(', ');

/** Days from [today] (ISO weekday) to the next order day after it; 7 when it orders once a week. */
export function daysToNextOrder(today: number, orderDays: number[]): number {
  for (let n = 1; n <= 7; n++) {
    const d = ((today - 1 + n) % 7) + 1;
    if (orderDays.includes(d)) return n;
  }
  return 7;
}

/**
 * What to order for one product: enough to last until the delivery after
 * next (the next order day, plus delivery and a few spare days), on top of
 * its alert level, less what is on hand and already ordered. Zero when it
 * will last. Weighed products are left to the owner.
 */
export function autoOrderQty(l: StockLevel, horizonDays: number, onOrder: number): number {
  if (l.kg || !l.active) return 0;
  const perDay = l.sold / SALES_DAYS;
  const have = Math.max(0, l.onHand) + onOrder;
  const lastsUntil = perDay > 0 ? have / perDay : Infinity;
  const needed = l.state !== 'ok' || lastsUntil <= horizonDays;
  if (!needed) return 0;
  const target = Math.ceil(perDay * (horizonDays + SAFETY_DAYS)) + l.alertAt;
  const qty = Math.max(target, 2 * l.alertAt, 1) - have;
  return Math.max(0, Math.min(100_000, qty));
}

/**
 * On a supplier's order day, drafts an order for what will run out before
 * the next delivery, once per supplier per day. The owner checks it and
 * sends it (it shows under Needs your attention and in the morning email).
 * Returns the ids of orders made.
 */
export async function draftDueOrders(pool: pg.Pool, now = new Date()): Promise<string[]> {
  const due = await pool.query<{ supplier_id: string; store_id: string; order_days: number[]; today: number; day: string }>(
    `SELECT s.id AS supplier_id, s.store_id, s.order_days,
            extract(isodow FROM $1::timestamptz AT TIME ZONE st.timezone)::int AS today,
            to_char($1::timestamptz AT TIME ZONE st.timezone, 'YYYYMMDD') AS day
       FROM suppliers s JOIN stores st ON st.id = s.store_id
      WHERE extract(isodow FROM $1::timestamptz AT TIME ZONE st.timezone)::int = ANY(s.order_days)
        AND extract(hour FROM $1::timestamptz AT TIME ZONE st.timezone) >= $2
        -- One draft at a time: an unsent order for this supplier is enough.
        AND NOT EXISTS (SELECT 1 FROM purchase_orders o WHERE o.supplier_id = s.id AND o.status = 'draft')`,
    [now.toISOString(), DRAFT_FROM_HOUR],
  );
  const made: string[] = [];
  for (const s of due.rows) {
    const id = `auto-${s.supplier_id}-${s.day}`;
    try {
      const exists = await pool.query(`SELECT 1 FROM purchase_orders WHERE id = $1`, [id]);
      if (exists.rowCount) continue;
      const horizon = daysToNextOrder(s.today, s.order_days) + DELIVERY_DAYS;
      const [levels, onOrder] = await Promise.all([
        stockLevels(pool, s.store_id, { supplierId: s.supplier_id }),
        pool.query<{ product_id: string; q: string }>(
          `SELECT l.product_id, sum(l.quantity) AS q FROM purchase_order_lines l JOIN purchase_orders o ON o.id = l.order_id
            WHERE o.store_id = $1 AND o.status = 'ordered' GROUP BY l.product_id`,
          [s.store_id],
        ),
      ]);
      const ordered = new Map(onOrder.rows.map((r) => [r.product_id, Number(r.q)]));
      const lines = levels
        .map((l) => ({ l, qty: autoOrderQty(l, horizon, ordered.get(l.id) ?? 0) }))
        .filter((x) => x.qty > 0)
        .slice(0, 300);
      if (!lines.length) continue;
      const ok = await inTransaction(pool, async (c) => {
        await c.query(`SELECT 1 FROM stores WHERE id = $1 FOR UPDATE`, [s.store_id]);
        const r = await c.query(
          `INSERT INTO purchase_orders (id, store_id, supplier_id, number, status, auto)
           VALUES ($1, $2, $3, (SELECT coalesce(max(number), 0) + 1 FROM purchase_orders WHERE store_id = $2), 'draft', true)
           ON CONFLICT (id) DO NOTHING`,
          [id, s.store_id, s.supplier_id],
        );
        if (!r.rowCount) return false;
        for (const { l, qty } of lines) {
          await c.query(
            `INSERT INTO purchase_order_lines (order_id, product_id, quantity, unit_cost_cents) VALUES ($1, $2, $3, $4)`,
            [id, l.id, qty, l.costCents],
          );
        }
        return true;
      });
      if (ok) made.push(id);
    } catch (e) {
      // One supplier's problem must not stop the others.
      console.error(`auto order for supplier ${s.supplier_id} failed:`, e instanceof Error ? e.message : e);
    }
  }
  return made;
}
