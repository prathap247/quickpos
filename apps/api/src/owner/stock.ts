import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { isEmail, type Mailer } from '../alerts/email.js';
import { sendLowStockAlert } from '../alerts/low-stock.js';
import { qtyText, SALES_DAYS, type StockLevel, stockLevels } from '../alerts/stock-levels.js';
import { guard, shell } from './backoffice.js';
import { esc, money, notice, parseMoney } from './html.js';
import { csvCell } from './reports.js';
import { parseExpiry } from './expiry.js';
import type { Owner } from './routes.js';

/**
 * Owner stock dashboard: everything on hand with sales speed, days left and
 * a suggested order; and, per product, receive, adjust, count, alert level
 * and archive. Every change is a stock movement marked as made on the owner
 * page, so tills pick up the new level at their next sync and the history
 * says who did it. Also the daily low stock email settings.
 */

type Form = Record<string, string | undefined>;
const str = (v: unknown, max = 200) => z.string().trim().max(max).catch('').parse(v);

const SHOW = ['all', 'low', 'out', 'archived'] as const;
type Show = (typeof SHOW)[number];
const SORT = { need: 'Needs attention first', name: 'Name', days: 'Runs out soonest', sold: 'Best sellers', value: 'Highest value' } as const;
type Sort = keyof typeof SORT;

const REASON: Record<string, string> = { receive: 'Delivery', adjust: 'Adjustment', stocktake: 'Stocktake', sale: 'Sale', refund: 'Refund' };
const ADJUST = ['Damaged', 'Expired', 'Stolen', 'Found', 'Used in store', 'Returned to supplier', 'Other'] as const;

/** Messages after a change, by code, so nothing from the address is shown as text. */
const MSG: Record<string, [string, boolean?]> = {
  received: ['Delivery added.'],
  adjusted: ['Adjustment saved.'],
  counted: ['Count saved. On hand now matches your count.'],
  same: ['That matches what QuickPOS has. Nothing changed.'],
  alert: ['Alert level saved.'],
  archived: ['Archived. It is off the tills and out of stock lists. Sales history is kept.'],
  restored: ['Back on sale. Tills get it at their next sync.'],
  qty: ['Enter a quantity, like 12, or 1.250 for kg.', true],
  zero: ['Enter a change other than 0.', true],
  cost: ['Enter the cost like 2.40, or leave it blank.', true],
  expires: ['Pick the best-before date from the calendar, or leave it blank.', true],
  saved: ['Email settings saved.'],
  emails: ['Enter up to 5 email addresses, separated by commas.', true],
  test: ['Test email sent. Check the inbox (and spam folder).'],
  testnothing: ['Add an email address first, then send a test.', true],
  testfail: ['The test email could not be sent. See "Last emails" below.', true],
  nomail: ['Email is not set up on this server yet. See docs/deploy.md.', true],
};

const daysText = (d: number | null) => (d == null ? '' : d === 0 ? 'Today' : d === 1 ? '1 day' : `${d} days`);
const stateTag = (s: StockLevel['state']) =>
  s === 'out' ? ' <span class="tag refund">Out</span>' : s === 'low' ? ' <span class="tag low">Low</span>' : '';
const stateCls = (s: StockLevel['state']) => (s === 'out' ? 'bad' : s === 'low' ? 'warn' : '');

/** A quantity typed on the page: whole units, or kg (up to 3 decimals) to grams. */
export function parseQty(v: unknown, kg: boolean, signed = false): number | undefined {
  const t = String(v ?? '').trim().replace(/\s*kg$/i, '').replace(/,/g, '');
  const re = kg ? /^[-+]?\d{1,4}(\.\d{1,3})?$/ : /^[-+]?\d{1,6}$/;
  if (!re.test(t) || (!signed && t.startsWith('-'))) return undefined;
  const n = kg ? Math.round(Number(t) * 1000) : Number(t);
  return Number.isFinite(n) ? n : undefined;
}

const inputQty = (n: number, kg: boolean) => (kg ? (n / 1000).toFixed(3) : String(n));

function sortLevels(rows: StockLevel[], sort: Sort): StockLevel[] {
  const rank = { out: 0, low: 1, ok: 2 } as const;
  const days = (r: StockLevel) => r.daysLeft ?? Number.MAX_SAFE_INTEGER;
  const by: Record<Sort, (a: StockLevel, b: StockLevel) => number> = {
    need: (a, b) => rank[a.state] - rank[b.state] || days(a) - days(b) || a.onHand - b.onHand || a.name.localeCompare(b.name),
    name: (a, b) => a.name.localeCompare(b.name),
    days: (a, b) => days(a) - days(b) || a.name.localeCompare(b.name),
    sold: (a, b) => b.sold / (b.kg ? 1000 : 1) - a.sold / (a.kg ? 1000 : 1) || a.name.localeCompare(b.name),
    value: (a, b) => b.valueCents - a.valueCents || a.name.localeCompare(b.name),
  };
  return [...rows].sort(by[sort]);
}

interface Filters {
  q: string;
  show: Show;
  category: string;
  supplier: string;
  sort: Sort;
}

function filtersOf(query: Form): Filters {
  return {
    q: str(query.q, 100),
    show: z.enum(SHOW).catch('all').parse(query.show),
    category: str(query.category, 100),
    supplier: str(query.supplier, 64),
    sort: z.enum(Object.keys(SORT) as [Sort, ...Sort[]]).catch('need').parse(query.sort),
  };
}

const filterQs = (f: Filters, over: Partial<Filters> = {}) => {
  const all = { ...f, ...over };
  const p = new URLSearchParams();
  for (const [k, v] of Object.entries(all)) if (v && !(k === 'show' && v === 'all') && !(k === 'sort' && v === 'need')) p.set(k, v);
  const s = p.toString();
  return s ? `?${s.replace(/&/g, '&amp;')}` : '';
};

async function loadLevels(pool: pg.Pool, o: Owner, f: Filters) {
  const rows = await stockLevels(pool, o.storeId, {
    q: f.q,
    category: f.category,
    supplierId: f.supplier,
    archived: f.show === 'archived',
  });
  return rows;
}

async function moveStock(
  pool: pg.Pool,
  o: Owner,
  productId: string,
  quantity: number,
  reason: 'receive' | 'adjust' | 'stocktake',
  note: string | null,
  unitCostCents: number | null = null,
  expiresOn: string | null = null,
) {
  await pool.query(
    `INSERT INTO stock_movements (store_id, product_id, quantity, reason, client_id, note, staff_name, unit_cost_cents, expires_on)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)`,
    [o.storeId, productId, quantity, reason, `web-${randomUUID()}`, note, `${o.name} (owner page)`, unitCostCents, expiresOn],
  );
}

export const stockRoutes =
  (pool: pg.Pool, mail: { mailer?: Mailer; publicUrl?: string } = {}): FastifyPluginAsync =>
  async (app) => {
    // ---- dashboard -------------------------------------------------------------
    app.get('/owner/stock', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const query = req.query as Form;
      const f = filtersOf(query);
      const [levels, cats, sups, store, moves, log, allTime] = await Promise.all([
        loadLevels(pool, o, f),
        pool.query<{ c: string }>(`SELECT DISTINCT category AS c FROM products WHERE store_id = $1 AND category IS NOT NULL AND category <> '' ORDER BY 1 LIMIT 300`, [o.storeId]),
        pool.query<{ id: string; name: string }>(`SELECT id, name FROM suppliers WHERE store_id = $1 ORDER BY name`, [o.storeId]),
        pool.query<{ low_stock_default: number; alert_emails: string[]; alert_hour: number }>(
          `SELECT low_stock_default, alert_emails, alert_hour FROM stores WHERE id = $1`,
          [o.storeId],
        ),
        pool.query<{ at: string; id: string; name: string; quantity: number; reason: string; note: string | null; staff_name: string | null; kg: boolean }>(
          `SELECT to_char(m.created_at AT TIME ZONE $2, 'DD Mon HH24:MI') AS at, p.id, p.name, m.quantity, m.reason, m.note, m.staff_name,
                  p.sold_by_weight AS kg
             FROM stock_movements m JOIN products p ON p.id = m.product_id
            WHERE m.store_id = $1 AND m.reason IN ('receive', 'adjust', 'stocktake')
            ORDER BY m.created_at DESC LIMIT 30`,
          [o.storeId, o.tz],
        ),
        pool.query<{ at: string; recipients: string[]; items: number; status: string; error: string | null }>(
          `SELECT to_char(sent_at AT TIME ZONE $2, 'DD Mon HH24:MI') AS at, recipients, items, status, error
             FROM alert_log WHERE store_id = $1 ORDER BY sent_at DESC LIMIT 5`,
          [o.storeId, o.tz],
        ),
        // Everything ever sold (refunds take it back off).
        pool.query<{ total: string | null; bills: string; units: string | null }>(
          `SELECT (SELECT sum(total_cents) FROM sales WHERE store_id = $1 AND status IN ('completed', 'refund')) AS total,
                  (SELECT count(*) FROM sales WHERE store_id = $1 AND status = 'completed') AS bills,
                  (SELECT sum(-m.quantity) FROM stock_movements m JOIN products p ON p.id = m.product_id
                    WHERE m.store_id = $1 AND m.reason IN ('sale', 'refund') AND NOT p.sold_by_weight) AS units`,
          [o.storeId],
        ),
      ]);
      const s = store.rows[0]!;
      const value = levels.reduce((a, r) => a + r.valueCents, 0);
      const unitsOnHand = levels.reduce((a, r) => a + (r.kg ? 0 : Math.max(r.onHand, 0)), 0);
      const kgOnHand = levels.reduce((a, r) => a + (r.kg ? Math.max(r.onHand, 0) : 0), 0);
      const sold = allTime.rows[0]!;
      const low = levels.filter((r) => r.state === 'low').length;
      const out = levels.filter((r) => r.state === 'out').length;
      const shown = sortLevels(f.show === 'low' || f.show === 'out' ? levels.filter((r) => r.state === f.show) : levels, f.sort);
      const filtered = !!(f.q || f.category || f.supplier);

      const rows = shown
        .map(
          (r) => `<tr><td><a href="/owner/stock/item?id=${encodeURIComponent(r.id)}">${esc(r.name)}</a>${r.category ? ` <span class="mute">· ${esc(r.category)}</span>` : ''}${stateTag(r.state)}${r.supplier ? `<div class="mute small" style="margin:0">${esc(r.supplier)}</div>` : ''}</td>
          <td class="n ${stateCls(r.state)}"><b>${esc(qtyText(r.onHand, r.kg))}</b></td>
          <td class="n mute">${esc(qtyText(r.alertAt, r.kg))}</td>
          <td class="n">${esc(qtyText(r.sold, r.kg))}</td>
          <td class="n ${r.daysLeft != null && r.daysLeft <= 3 ? 'warn' : ''}">${r.state === 'out' ? '' : esc(daysText(r.daysLeft))}</td>
          <td class="n">${r.suggest ? `<b>${esc(qtyText(r.suggest, r.kg))}</b>` : ''}</td>
          <td class="n">${money(r.valueCents)}</td>
          <td><a class="btn" href="/owner/stock/item?id=${encodeURIComponent(r.id)}">Change</a></td></tr>`,
        )
        .join('');

      const tileLink = (show: Show, v: string, label: string, cls = '') =>
        `<a class="tile link${f.show === show && show !== 'all' ? ' on' : ''}" href="/owner/stock${filterQs(f, { show: f.show === show ? 'all' : show })}"><b class="${cls}">${v}</b><span>${esc(label)}</span></a>`;
      const title =
        f.show === 'low' ? 'Running low' : f.show === 'out' ? 'Out of stock' : f.show === 'archived' ? 'Archived products' : 'Stock on hand';
      const opt = (v: string, label: string, on: string) => `<option value="${esc(v)}"${v === on ? ' selected' : ''}>${esc(label)}</option>`;
      const m = MSG[str(query.msg, 20)];

      const statusText: Record<string, string> = { sent: 'Sent', test: 'Test sent', nothing: 'Nothing low, not sent', failed: 'Failed' };
      const logRows = log.rows
        .map(
          (l) => `<tr><td>${esc(l.at)}</td><td>${esc(statusText[l.status] ?? l.status)}${l.error ? `<div class="bad small" style="margin:0">${esc(l.error)}</div>` : ''}</td>
            <td class="n">${l.items}</td><td class="mute">${esc(l.recipients.join(', '))}</td></tr>`,
        )
        .join('');
      const hours = Array.from({ length: 24 }, (_, h) => opt(String(h), `${h % 12 || 12}:00 ${h < 12 ? 'am' : 'pm'}`, String(s.alert_hour))).join('');

      const body = `
        ${m ? notice(m[0], m[1]) : ''}${query.saved === '1' ? notice('Saved.') : ''}
        <div class="tiles">
          <div class="tile"><b>${unitsOnHand.toLocaleString('en-AU')}</b><span>Total units on hand${kgOnHand ? ` + ${esc(qtyText(kgOnHand, true))}` : ''}</span></div>
          <div class="tile"><b>${money(value)}</b><span>Stock value at cost</span></div>
          <div class="tile"><b>${money(sold.total ?? 0)}</b><span>All-time sales · ${Number(sold.bills).toLocaleString('en-AU')} bills, ${Number(sold.units ?? 0).toLocaleString('en-AU')} units</span></div>
          ${tileLink('low', String(low), 'Running low', low ? 'warn' : '')}
          ${tileLink('out', String(out), 'Out of stock', out ? 'bad' : '')}
          ${tileLink('all', String(levels.length), filtered ? 'Products matching' : f.show === 'archived' ? 'Archived' : 'Products')}
        </div>
        <section class="card">
          <form method="get" action="/owner/stock" class="row" style="margin-bottom:12px">
            <input type="search" name="q" value="${esc(f.q)}" placeholder="Name or barcode" aria-label="Search by name or barcode">
            <select name="category" aria-label="Category"><option value="">All categories</option>${cats.rows.map((c) => opt(c.c, c.c, f.category)).join('')}</select>
            <select name="supplier" aria-label="Supplier"><option value="">All suppliers</option>${sups.rows.map((x) => opt(x.id, x.name, f.supplier)).join('')}</select>
            <select name="show" aria-label="Show">${opt('all', 'On sale', f.show)}${opt('low', 'Running low', f.show)}${opt('out', 'Out of stock', f.show)}${opt('archived', 'Archived', f.show)}</select>
            <select name="sort" aria-label="Sort">${Object.entries(SORT).map(([k, v]) => opt(k, v, f.sort)).join('')}</select>
            <button class="ghost" type="submit">Apply</button>
            ${filtered || f.show !== 'all' || f.sort !== 'need' ? '<a class="small" href="/owner/stock">Clear</a>' : ''}
          </form>
          <div class="actions" style="margin:0 0 12px">
            <a class="btn" href="/owner/products/edit">Add product</a>
            <a class="btn" href="/owner/stock.csv${filterQs(f)}">Download CSV</a>
            <a class="btn" href="/owner/orders">Purchase orders</a>
            <a class="btn" href="/owner/expiry">Best-before dates</a>
          </div>
          <h2>${title} (${shown.length})${f.show !== 'all' ? ` <a class="mute small" href="/owner/stock${filterQs(f, { show: 'all' })}">Show all</a>` : ''}</h2>
          ${
            shown.length
              ? `<div class="scroll"><table><tr><th>Product</th><th class="n">On hand</th><th class="n">Alert at</th><th class="n">Sold (${SALES_DAYS / 7} wks)</th><th class="n">Runs out in</th><th class="n">Order</th><th class="n">Value</th><th></th></tr>${rows}</table></div>
                 <p class="mute small" style="margin:8px 0 0">"Order" covers 2 weeks of recent sales plus the alert level. "Runs out in" uses the last ${SALES_DAYS / 7} weeks of sales.</p>`
              : `<p class="mute">${filtered ? 'No products match.' : f.show === 'archived' ? 'Nothing archived.' : levels.length ? 'Nothing here right now.' : 'No products yet. Add one here, or they arrive when a till syncs.'}</p>`
          }
        </section>
        <section class="card" id="alerts"><h2>Morning email</h2>
          <p class="mute" style="margin-top:0">Every morning, QuickPOS emails yesterday's takings against last week, anything that needs you (cash short at end of day, cost rises to price, offers ending, money owed, a till gone quiet), and what is out or running low grouped by supplier with how many to order. One email, so you need not open this site to know the shop is fine.</p>
          ${mail.mailer ? '' : '<p class="notice bad">Email is not set up on this server yet, so nothing will be sent. See "Low stock email" in docs/deploy.md.</p>'}
          <form method="post" action="/owner/stock/alerts" class="fields">
            <label>Send to (up to 5, separated by commas)<input name="emails" type="text" inputmode="email" value="${esc(s.alert_emails.join(', '))}" placeholder="owner@myshop.com.au"></label>
            <label>Send at (shop time)<select name="hour">${hours}</select></label>
            <div class="actions" style="align-self:end;margin:0"><button type="submit">Save</button></div>
          </form>
          <form method="post" action="/owner/stock/alerts/test" class="actions"><button class="ghost" type="submit">Send a test email now</button>
            <span class="mute small">Leave "Send to" empty to turn the email off.</span></form>
          ${log.rows.length ? `<h2 style="margin-top:16px">Last emails</h2><div class="scroll"><table><tr><th>When</th><th>Result</th><th class="n">Products</th><th>To</th></tr>${logRows}</table></div>` : ''}
        </section>
        <section class="card"><h2>Low stock level</h2>
          <form method="post" action="/owner/settings/low-stock" class="row">
            <label for="low">Show a product as running low at</label>
            <input id="low" name="lowStockDefault" type="number" min="0" max="100000" value="${esc(s.low_stock_default)}" required style="width:90px">
            <span>or fewer</span> <button type="submit">Save</button>
          </form>
          <p class="mute">This is for every product. To give one product its own level, open it with Change.</p>
        </section>
        <section class="card"><h2>Latest deliveries, adjustments and counts</h2>
          ${
            moves.rows.length
              ? `<div class="scroll"><table><tr><th>When</th><th>Product</th><th>Type</th><th>By</th><th class="n">Change</th></tr>${moves.rows
                  .map(
                    (x) => `<tr><td>${esc(x.at)}</td><td><a href="/owner/stock/item?id=${encodeURIComponent(x.id)}">${esc(x.name)}</a></td><td>${esc(REASON[x.reason] ?? x.reason)}${x.note ? ` <span class="mute">· ${esc(x.note)}</span>` : ''}</td>
                      <td>${esc(x.staff_name ?? '')}</td><td class="n ${x.quantity < 0 ? 'bad' : ''}">${x.quantity > 0 ? '+' : ''}${esc(qtyText(x.quantity, x.kg))}</td></tr>`,
                  )
                  .join('')}</table></div>`
              : '<p class="mute">None yet. Open a product with Change, or use Stock on a till.</p>'
          }
        </section>`;
      return shell(o, 'stock', 'Stock', body);
    });

    app.get('/owner/stock.csv', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const f = filtersOf(req.query as Form);
      const all = sortLevels(await loadLevels(pool, o, f), f.sort);
      const rows = f.show === 'low' || f.show === 'out' ? all.filter((r) => r.state === f.show) : all;
      const num = (n: number, kg: boolean) => (kg ? (n / 1000).toFixed(3) : String(n));
      const head = ['Product', 'Category', 'Supplier', 'Unit', 'On hand', 'Alert at', `Sold last ${SALES_DAYS} days`, 'Days left', 'Suggested order', 'Cost', 'Value at cost', 'Status'];
      const lines = rows.map((r) =>
        [
          csvCell(r.name), csvCell(r.category), csvCell(r.supplier), r.kg ? 'kg' : 'each',
          num(r.onHand, r.kg), num(r.alertAt, r.kg), num(r.sold, r.kg), r.daysLeft ?? '', num(r.suggest, r.kg),
          (r.costCents / 100).toFixed(2), (r.valueCents / 100).toFixed(2), r.state === 'ok' ? 'OK' : r.state === 'low' ? 'Low' : 'Out',
        ].join(','),
      );
      const day = new Date().toISOString().slice(0, 10);
      reply.type('text/csv; charset=utf-8').header('content-disposition', `attachment; filename="stock-${day}.csv"`);
      return [head.join(','), ...lines].join('\r\n') + '\r\n';
    });

    // ---- one product -----------------------------------------------------------
    app.get('/owner/stock/item', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const query = req.query as Form;
      const id = str(query.id, 64);
      const p = (
        await pool.query<{ id: string; active: boolean; pack_of: string | null }>(
          `SELECT id, active, pack_of FROM products WHERE store_id = $1 AND id = $2`,
          [o.storeId, id],
        )
      ).rows[0];
      if (!p) return reply.redirect('/owner/stock', 303);
      // A pack's stock is its single's.
      if (p.pack_of) return reply.redirect(`/owner/stock/item?id=${encodeURIComponent(p.pack_of)}`, 303);
      const [r] = await stockLevels(pool, o.storeId, { ids: [id], archived: !p.active });
      if (!r) return reply.redirect('/owner/stock', 303);
      const history = (
        await pool.query<{ at: string; quantity: number; reason: string; note: string | null; staff_name: string | null }>(
          `SELECT to_char(created_at AT TIME ZONE $3, 'DD Mon YYYY HH24:MI') AS at, quantity, reason, note, staff_name
             FROM stock_movements WHERE store_id = $1 AND product_id = $2 ORDER BY created_at DESC, id DESC LIMIT 40`,
          [o.storeId, id, o.tz],
        )
      ).rows;
      const m = MSG[str(query.msg, 20)];
      const unit = r.kg ? 'kg' : 'units';
      const step = r.kg ? ' step="0.001"' : ' step="1"';
      const hidden = `<input type="hidden" name="id" value="${esc(r.id)}">`;
      const tile = (label: string, v: string, cls = '') => `<div class="tile"><b class="${cls}">${v}</b><span>${esc(label)}</span></div>`;

      const body = `
        <p><a href="/owner/stock">← Stock</a></p>
        ${m ? notice(m[0], m[1]) : ''}
        <section class="card"><h2 style="font-size:18px">${esc(r.name)}${stateTag(r.state)}${r.active ? '' : ' <span class="tag">Archived</span>'}</h2>
          <p class="mute" style="margin:0">${[r.category, r.supplier, `Cost ${money(r.costCents)}${r.kg ? '/kg' : ''}`, `Price ${money(r.priceCents)}${r.kg ? '/kg' : ''}`]
            .filter(Boolean)
            .map((x) => esc(x))
            .join(' · ')}
            · <a href="/owner/products/edit?id=${encodeURIComponent(r.id)}">Edit product details</a></p>
        </section>
        <div class="tiles">
          ${tile('On hand', esc(qtyText(r.onHand, r.kg)), stateCls(r.state))}
          ${tile(`Sold last ${SALES_DAYS / 7} weeks`, esc(qtyText(r.sold, r.kg)))}
          ${tile('Runs out in', esc(r.state === 'out' ? 'Already out' : daysText(r.daysLeft) || 'No recent sales'))}
          ${tile('Suggested order', esc(r.suggest ? qtyText(r.suggest, r.kg) : 'None needed'))}
          ${tile('Value at cost', money(r.valueCents))}
        </div>
        ${
          r.active
            ? `<div class="grid2">
        <section class="card"><h2>Receive a delivery</h2>
          <form method="post" action="/owner/stock/item" class="fields">${hidden}<input type="hidden" name="action" value="receive">
            <label>Quantity received (${unit})<input name="quantity" type="number" min="0"${step} required></label>
            <label>Cost each, ex GST (optional)<input name="cost" type="text" inputmode="decimal" placeholder="${esc((r.costCents / 100).toFixed(2))}"></label>
            <label>Best before (optional)<input name="expires" type="date"></label>
            <label>Note (optional)<input name="note" type="text" maxlength="200" placeholder="Invoice number"></label>
            <div class="actions" style="align-self:end;margin:0"><button type="submit">Add to stock</button></div>
          </form>
          <p class="mute small" style="margin:8px 0 0">A new cost updates the product, and shows under Products → Cost changes.</p>
        </section>
        <section class="card"><h2>Adjust</h2>
          <form method="post" action="/owner/stock/item" class="fields">${hidden}<input type="hidden" name="action" value="adjust">
            <label>Change (${unit}, minus to take off)<input name="quantity" type="number"${step} required placeholder="-2"></label>
            <label>Reason<select name="reason">${ADJUST.map((a) => `<option>${esc(a)}</option>`).join('')}</select></label>
            <label>Note (optional)<input name="note" type="text" maxlength="200"></label>
            <div class="actions" style="align-self:end;margin:0"><button type="submit">Save adjustment</button></div>
          </form>
        </section>
        <section class="card"><h2>Count (stocktake)</h2>
          <form method="post" action="/owner/stock/item" class="fields">${hidden}<input type="hidden" name="action" value="count">
            <label>Counted on the shelf (${unit})<input name="quantity" type="number" min="0"${step} required value="${esc(inputQty(Math.max(0, r.onHand), r.kg))}"></label>
            <div class="actions" style="align-self:end;margin:0"><button type="submit">Save count</button></div>
          </form>
          <p class="mute small" style="margin:8px 0 0">QuickPOS adds or takes off the difference, so on hand becomes your count.</p>
        </section>
        <section class="card"><h2>Low stock alert</h2>
          <form method="post" action="/owner/stock/item" class="fields">${hidden}<input type="hidden" name="action" value="alert">
            <label>Running low at (${r.kg ? 'kg' : 'units'}, blank = shop default)<input name="alertAt" type="number" min="0" step="1" value="${r.ownAlert ? esc(r.alertAt / (r.kg ? 1000 : 1)) : ''}" placeholder="${esc(r.ownAlert ? '' : String(r.alertAt / (r.kg ? 1000 : 1)))}"></label>
            <div class="actions" style="align-self:end;margin:0"><button type="submit">Save level</button></div>
          </form>
        </section>
        </div>`
            : ''
        }
        <section class="card"><h2>History</h2>
          ${
            history.length
              ? `<div class="scroll"><table><tr><th>When</th><th>Type</th><th>By</th><th class="n">Change</th></tr>${history
                  .map(
                    (x) => `<tr><td>${esc(x.at)}</td><td>${esc(REASON[x.reason] ?? x.reason)}${x.note ? ` <span class="mute">· ${esc(x.note)}</span>` : ''}</td><td>${esc(x.staff_name ?? '')}</td>
                      <td class="n ${x.quantity < 0 ? 'bad' : ''}">${x.quantity > 0 ? '+' : ''}${esc(qtyText(x.quantity, r.kg))}</td></tr>`,
                  )
                  .join('')}</table></div>`
              : '<p class="mute">No stock changes yet.</p>'
          }
        </section>
        <section class="card"><h2>${r.active ? 'Archive' : 'Restore'}</h2>
          <form method="post" action="/owner/stock/item" class="row">${hidden}<input type="hidden" name="action" value="${r.active ? 'archive' : 'restore'}">
            <button class="${r.active ? 'danger' : ''}" type="submit">${r.active ? 'Archive this product' : 'Put back on sale'}</button>
            <span class="mute">${r.active ? 'Takes it off the tills and out of stock lists. Past sales, refunds and reports keep it, so it is never fully deleted. You can restore it any time.' : 'It goes back on the tills at their next sync.'}</span>
          </form>
        </section>`;
      return shell(o, 'stock', r.name, body);
    });

    app.post('/owner/stock/item', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const id = str(f.id, 64);
      const p = (
        await pool.query<{ id: string; name: string; kg: boolean; cost_cents: string; active: boolean }>(
          `SELECT id, name, sold_by_weight AS kg, cost_cents, active FROM products WHERE store_id = $1 AND id = $2 AND pack_of IS NULL`,
          [o.storeId, id],
        )
      ).rows[0];
      if (!p) return reply.redirect('/owner/stock', 303);
      const back = (msg: string) => reply.redirect(`/owner/stock/item?id=${encodeURIComponent(p.id)}&msg=${msg}`, 303);
      const note = str(f.note) || null;
      const action = str(f.action, 20);
      if (!p.active && action !== 'restore') return back('qty');

      switch (action) {
        case 'receive': {
          const q = parseQty(f.quantity, p.kg);
          if (q === undefined) return back('qty');
          if (q === 0) return back('zero');
          const costText = str(f.cost, 20);
          const cost = costText ? parseMoney(costText) : undefined;
          if (costText && cost === undefined) return back('cost');
          const expiresText = str(f.expires, 20);
          const expires = expiresText ? parseExpiry(expiresText) : undefined;
          if (expiresText && !expires) return back('expires');
          await moveStock(pool, o, p.id, q, 'receive', note, cost ?? null, p.kg ? null : (expires ?? null));
          if (cost !== undefined && cost !== Number(p.cost_cents)) {
            await pool.query(
              `UPDATE products SET previous_cost_cents = cost_cents, cost_changed_at = clock_timestamp(), cost_cents = $3, updated_at = clock_timestamp()
                WHERE id = $1 AND store_id = $2`,
              [p.id, o.storeId, cost],
            );
          }
          req.log.info({ storeId: o.storeId, by: o.userId, productId: p.id, quantity: q }, 'stock received on owner page');
          return back('received');
        }
        case 'adjust': {
          const q = parseQty(f.quantity, p.kg, true);
          if (q === undefined) return back('qty');
          if (q === 0) return back('zero');
          const reason = z.enum(ADJUST).catch('Other').parse(f.reason);
          await moveStock(pool, o, p.id, q, 'adjust', note ? `${reason}: ${note}` : reason);
          req.log.info({ storeId: o.storeId, by: o.userId, productId: p.id, quantity: q }, 'stock adjusted on owner page');
          return back('adjusted');
        }
        case 'count': {
          const counted = parseQty(f.quantity, p.kg);
          if (counted === undefined) return back('qty');
          const client = await pool.connect();
          try {
            // Locks the product so two counts at once cannot both add the difference.
            await client.query('BEGIN');
            await client.query(`SELECT 1 FROM products WHERE id = $1 FOR UPDATE`, [p.id]);
            const onHand = Number(
              (await client.query<{ q: string }>(`SELECT coalesce(sum(quantity), 0) AS q FROM stock_movements WHERE store_id = $1 AND product_id = $2`, [o.storeId, p.id])).rows[0]!.q,
            );
            const diff = counted - onHand;
            if (diff !== 0) {
              await client.query(
                `INSERT INTO stock_movements (store_id, product_id, quantity, reason, client_id, note, staff_name)
                 VALUES ($1, $2, $3, 'stocktake', $4, $5, $6)`,
                [o.storeId, p.id, diff, `web-${randomUUID()}`, `Counted ${qtyText(counted, p.kg)}`, `${o.name} (owner page)`],
              );
            }
            await client.query('COMMIT');
            req.log.info({ storeId: o.storeId, by: o.userId, productId: p.id, diff }, 'stock counted on owner page');
            return back(diff === 0 ? 'same' : 'counted');
          } catch (e) {
            await client.query('ROLLBACK').catch(() => {});
            throw e;
          } finally {
            client.release();
          }
        }
        case 'alert': {
          const t = str(f.alertAt, 10);
          const v = t === '' ? null : z.coerce.number().int().min(0).max(100_000).safeParse(t);
          if (v && !v.success) return back('qty');
          await pool.query(`UPDATE products SET reorder_at = $3, updated_at = clock_timestamp() WHERE id = $1 AND store_id = $2`, [
            p.id, o.storeId, v ? v.data : null,
          ]);
          return back('alert');
        }
        case 'archive':
        case 'restore': {
          const on = action === 'restore';
          // Packs of this product go with it.
          await pool.query(
            `UPDATE products SET active = $3, updated_at = clock_timestamp() WHERE store_id = $2 AND (id = $1 OR pack_of = $1)`,
            [p.id, o.storeId, on],
          );
          req.log.info({ storeId: o.storeId, by: o.userId, productId: p.id, active: on }, 'product archive changed on owner page');
          return back(on ? 'restored' : 'archived');
        }
        default:
          return back('qty');
      }
    });

    // ---- low stock email ---------------------------------------------------------
    app.post('/owner/stock/alerts', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const emails = [...new Set(str(f.emails, 1000).split(/[,;\s]+/).filter(Boolean).map((e) => e.toLowerCase()))];
      if (emails.length > 5 || !emails.every(isEmail)) return reply.redirect('/owner/stock?msg=emails#alerts', 303);
      const hour = z.coerce.number().int().min(0).max(23).catch(7).parse(f.hour);
      // A change of time today should still send today if that hour is still to come.
      await pool.query(
        `UPDATE stores SET alert_emails = $2, alert_hour = $3,
                alert_last_sent_on = CASE WHEN alert_hour <> $3 AND extract(hour FROM now() AT TIME ZONE timezone) < $3
                                          THEN NULL ELSE alert_last_sent_on END
          WHERE id = $1`,
        [o.storeId, emails, hour],
      );
      req.log.info({ storeId: o.storeId, by: o.userId, recipients: emails.length, hour }, 'low stock email settings changed');
      return reply.redirect('/owner/stock?msg=saved#alerts', 303);
    });

    app.post('/owner/stock/alerts/test', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      if (!mail.mailer) return reply.redirect('/owner/stock?msg=nomail#alerts', 303);
      const r = await sendLowStockAlert(pool, mail.mailer, o.storeId, { test: true, publicUrl: mail.publicUrl });
      const msg = r.status === 'failed' ? 'testfail' : r.status === 'nothing' ? 'testnothing' : 'test';
      return reply.redirect(`/owner/stock?msg=${msg}#alerts`, 303);
    });
  };
