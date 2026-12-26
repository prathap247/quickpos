import type pg from 'pg';
import { stockLevels } from '../alerts/stock-levels.js';
import { costChanges } from './shop.js';
import { esc, money } from './html.js';
import { batches, expiryWarnDays } from './expiry.js';

/** One thing the owner should look at, with where to fix it. */
export interface AttentionItem {
  text: string;
  href: string;
  /** "bad" for money or stock problems, "warn" for things to check. */
  tone: 'bad' | 'warn';
}

/** A till that has not been heard from for this long is called out. */
const SILENT_HOURS = 24;

/**
 * Everything that needs the owner, in one list, so they do not have to
 * open every page to find out: cash or card that did not balance at end of
 * day, stock that is out or low, cost rises waiting for a new price, offers
 * ending today, money owed on pay later, tills gone quiet, batches near
 * or past their best-before date and supplier orders drafted on order day.
 */
export async function attentionItems(pool: pg.Pool, storeId: string, tz: string): Promise<AttentionItem[]> {
  const [levels, costs, settle, offers, owed, quiet, dated, warnDays, drafts] = await Promise.all([
    stockLevels(pool, storeId),
    costChanges(pool, storeId, 30, tz),
    pool.query<{ day: string; till: string | null; cash: string; card: string | null }>(
      // The latest end of day per till, today or yesterday.
      `SELECT DISTINCT ON (s.register_id) to_char(s.trading_day, 'YYYY-MM-DD') AS day, d.name AS till,
              s.counted_cash_cents - s.expected_cash_cents AS cash,
              s.card_terminal_cents - s.card_system_cents AS card
         FROM settlements s
         LEFT JOIN LATERAL (SELECT dv.name FROM sales x JOIN devices dv ON dv.id = x.device_id
                             WHERE x.store_id = s.store_id AND x.register_id = s.register_id ORDER BY x.created_at DESC LIMIT 1) d ON true
        WHERE s.store_id = $1 AND s.trading_day >= (now() AT TIME ZONE $2)::date - 1
        ORDER BY s.register_id, s.created_at DESC`,
      [storeId, tz],
    ),
    pool.query<{ n: string }>(
      `SELECT count(*) AS n FROM offers
        WHERE store_id = $1 AND active AND ends_at > now()
          AND ends_at <= ((now() AT TIME ZONE $2)::date + 1)::timestamp AT TIME ZONE $2`,
      [storeId, tz],
    ),
    pool.query<{ owed: string | null; people: string }>(
      `SELECT sum(owed) AS owed, count(*) AS people FROM (
         SELECT sum(p.amount_cents) AS owed FROM payments p JOIN sales s ON s.id = p.sale_id
          WHERE s.store_id = $1 AND p.tender = 'account' AND s.member_id IS NOT NULL
          GROUP BY s.member_id HAVING sum(p.amount_cents) > 0) o`,
      [storeId],
    ),
    pool.query<{ name: string }>(
      `SELECT name FROM devices
        WHERE store_id = $1 AND revoked_at IS NULL AND last_seen_at IS NOT NULL
          AND last_seen_at < now() - make_interval(hours => $2) ORDER BY name`,
      [storeId, SILENT_HOURS],
    ),
    batches(pool, storeId, tz),
    expiryWarnDays(pool, storeId),
    pool.query<{ id: string; supplier: string; lines: string }>(
      `SELECT o.id, s.name AS supplier, (SELECT count(*) FROM purchase_order_lines l WHERE l.order_id = o.id) AS lines
         FROM purchase_orders o JOIN suppliers s ON s.id = o.supplier_id
        WHERE o.store_id = $1 AND o.status = 'draft' AND o.auto ORDER BY s.name`,
      [storeId],
    ),
  ]);

  const items: AttentionItem[] = [];
  const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;

  for (const s of settle.rows) {
    const till = s.till ?? 'A till';
    const cash = Number(s.cash);
    if (cash !== 0) {
      items.push({ text: `${till}: cash ${cash < 0 ? 'short' : 'over'} ${money(Math.abs(cash))} at end of day`, href: `/owner?date=${s.day}`, tone: 'bad' });
    }
    if (s.card != null && Number(s.card) !== 0) {
      items.push({ text: `${till}: card machine ${money(Math.abs(Number(s.card)))} ${Number(s.card) < 0 ? 'under' : 'over'} QuickPOS at end of day`, href: `/owner?date=${s.day}`, tone: 'bad' });
    }
  }
  const past = dated.filter((b) => b.daysLeft < 0).length;
  const soon = dated.filter((b) => b.daysLeft >= 0 && b.daysLeft <= warnDays && b.offerCents == null).length;
  if (past) items.push({ text: `${plural(past, 'batch', 'batches')} past best-before still on the shelf`, href: '/owner/expiry', tone: 'bad' });
  if (soon) items.push({ text: `${plural(soon, 'batch', 'batches')} expiring within ${plural(warnDays, 'day')}: mark down or clear`, href: '/owner/expiry', tone: 'warn' });
  for (const d of drafts.rows) {
    items.push({ text: `Order for ${d.supplier} is ready to check and send (${plural(Number(d.lines), 'product')})`, href: `/owner/orders/${encodeURIComponent(d.id)}`, tone: 'warn' });
  }
  const out = levels.filter((l) => l.state === 'out').length;
  const low = levels.filter((l) => l.state === 'low').length;
  if (out) items.push({ text: `${plural(out, 'product')} out of stock`, href: '/owner/stock?show=low', tone: 'bad' });
  if (low) items.push({ text: `${plural(low, 'product')} running low`, href: '/owner/stock?show=low', tone: 'warn' });
  const prices = costs.filter((c) => c.suggest != null).length;
  if (prices) items.push({ text: `${plural(prices, 'cost rise')} waiting for a new price (one tap each)`, href: '/owner/products/costs', tone: 'warn' });
  const ending = Number(offers.rows[0]?.n ?? 0);
  if (ending) items.push({ text: `${plural(ending, 'offer')} ending today`, href: '/owner/offers', tone: 'warn' });
  const owedCents = Number(owed.rows[0]?.owed ?? 0);
  if (owedCents > 0) {
    items.push({ text: `${money(owedCents)} owed on pay later by ${plural(Number(owed.rows[0]!.people), 'customer')}`, href: '/owner/cards', tone: 'warn' });
  }
  for (const d of quiet.rows) {
    items.push({ text: `${d.name} has not been in touch for over a day (switched off or offline?)`, href: '/owner/tills', tone: 'warn' });
  }
  return items;
}

/** The list as an owner-site card; an all-clear line when there is nothing. */
export function attentionCard(items: AttentionItem[]): string {
  if (!items.length) {
    return `<section class="card" id="attention"><h2>Needs your attention</h2><p class="ok" style="margin:0">All clear. Nothing needs you right now.</p></section>`;
  }
  return `<section class="card" id="attention"><h2>Needs your attention (${items.length})</h2>
    <ul class="attention">${items
      .map((i) => `<li class="${i.tone}"><a href="${esc(i.href)}">${esc(i.text)}</a></li>`)
      .join('')}</ul></section>`;
}
