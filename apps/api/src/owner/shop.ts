import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { marginBasisPoints } from '../core/money.js';
import { guard, like, shell } from './backoffice.js';
import { esc, money, notice } from './html.js';
import { csvCell } from './reports.js';

type Form = Record<string, string | undefined>;
const Day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const qs = (v: unknown) => z.string().trim().max(200).catch('').parse(v);
const pct = (bp: number | null) => (bp == null ? '' : `${(bp / 100).toFixed(1)}%`);

/**
 * The sell price that keeps [marginBp] at [costCents], rounded up to end in
 * 9 cents (3.42 becomes 3.49). Null when the margin is 100% or more.
 */
export function priceForMargin(costCents: number, marginBp: number, gstFree: boolean): number | null {
  if (marginBp >= 10000) return null;
  const exGst = Math.ceil((costCents * 10000) / (10000 - marginBp));
  const incl = gstFree ? exGst : Math.ceil((exGst * 11) / 10);
  return Math.floor((incl + 10) / 10) * 10 - 1;
}

export interface CostChange {
  id: string; name: string; price: number; cost: number; previous: number; gstFree: boolean; kg: boolean; at: string;
  /** Margin before and after the cost change, in basis points. */
  was: number | null; now: number | null;
  /** The price that keeps the old margin, when it is above today's price. */
  suggest: number | null;
}

/** Products whose supplier cost changed in the last [days] days, biggest rise first. */
export async function costChanges(pool: pg.Pool, storeId: string, days: number, tz: string): Promise<CostChange[]> {
  const { rows } = await pool.query<{ id: string; name: string; price_cents: string; cost_cents: string; previous_cost_cents: string;
    gst_free: boolean; sold_by_weight: boolean; at: string; repriced: boolean }>(
    `SELECT id, name, price_cents, cost_cents, previous_cost_cents, gst_free, sold_by_weight,
            to_char(cost_changed_at AT TIME ZONE $3, 'DD Mon') AS at,
            coalesce(price_changed_at >= cost_changed_at, false) AS repriced
       FROM products
      WHERE store_id = $1 AND active AND previous_cost_cents IS NOT NULL
        AND cost_changed_at > now() - make_interval(days => $2)
      ORDER BY (cost_cents - previous_cost_cents)::float / greatest(previous_cost_cents, 1) DESC, name LIMIT 500`,
    [storeId, days, tz],
  );
  return rows.map((r) => {
    const price = Number(r.price_cents);
    const cost = Number(r.cost_cents);
    const previous = Number(r.previous_cost_cents);
    const was = marginBasisPoints(price, previous, r.gst_free);
    // Once the price has been changed since the cost rise, it is dealt with.
    const s = cost > previous && was != null && !r.repriced ? priceForMargin(cost, was, r.gst_free) : null;
    return {
      id: r.id, name: r.name, price, cost, previous, gstFree: r.gst_free, kg: r.sold_by_weight, at: r.at,
      was, now: marginBasisPoints(price, cost, r.gst_free), suggest: s != null && s > price ? s : null,
    };
  });
}

// ---- EAN-13 barcodes for shelf labels --------------------------------------

const L = ['0001101', '0011001', '0010011', '0111101', '0100011', '0110001', '0101111', '0111011', '0110111', '0001011'];
const G = ['0100111', '0110011', '0011011', '0100001', '0011101', '0111001', '0000101', '0010001', '0001001', '0010111'];
const R = ['1110010', '1100110', '1101100', '1000010', '1011100', '1001110', '1010000', '1000100', '1001000', '1110100'];
const PARITY = ['LLLLLL', 'LLGLGG', 'LLGGLG', 'LLGGGL', 'LGLLGG', 'LGGLLG', 'LGGGLL', 'LGLGLG', 'LGLGGL', 'LGGLGL'];

/** True when [code] is 13 digits with a correct EAN check digit. */
export function validEan13(code: string): boolean {
  if (!/^\d{13}$/.test(code)) return false;
  const d = [...code].map(Number);
  const sum = d.slice(0, 12).reduce((a, n, i) => a + n * (i % 2 ? 3 : 1), 0);
  return (10 - (sum % 10)) % 10 === d[12];
}

/** The EAN-13 bar pattern (1 = bar) for a valid code; a 12-digit UPC-A gets a leading 0. */
export function ean13Bits(raw: string): string | null {
  const code = /^\d{12}$/.test(raw) ? `0${raw}` : raw;
  if (!validEan13(code)) return null;
  const d = [...code].map(Number);
  const parity = PARITY[d[0]!]!;
  let bits = '101';
  for (let i = 1; i <= 6; i++) bits += (parity[i - 1] === 'L' ? L : G)[d[i]!];
  bits += '01010';
  for (let i = 7; i <= 12; i++) bits += R[d[i]!];
  return bits + '101';
}

/** An EAN-13 as inline SVG, or null when the code is not a valid EAN-13 or UPC-A. */
export function ean13Svg(raw: string): string | null {
  const bits = ean13Bits(raw);
  if (!bits) return null;
  let rects = '';
  for (let i = 0; i < bits.length; ) {
    if (bits[i] === '1') {
      let w = 1;
      while (bits[i + w] === '1') w++;
      rects += `<rect x="${i + 9}" y="0" width="${w}" height="40"/>`;
      i += w;
    } else i++;
  }
  return `<svg class="bc" viewBox="0 0 113 40" preserveAspectRatio="none" role="img" aria-label="Barcode ${esc(raw)}">${rects}</svg>`;
}

// ---- accounting --------------------------------------------------------------

const TENDERS = ['cash', 'card', 'transfer', 'ubereats', 'doordash'] as const;
const Codes = z.object({
  sales: z.string().trim().max(20).catch('200'),
  gstFreeSales: z.string().trim().max(20).catch('200'),
  gst: z.string().trim().max(20).catch('820'),
  rounding: z.string().trim().max(20).catch('860'),
  cash: z.string().trim().max(20).catch('090'),
  card: z.string().trim().max(20).catch('090'),
  transfer: z.string().trim().max(20).catch('090'),
  ubereats: z.string().trim().max(20).catch('090'),
  doordash: z.string().trim().max(20).catch('090'),
});
type Codes = z.infer<typeof Codes>;
const CODE_LABELS: [keyof Codes, string][] = [
  ['sales', 'Sales (GST)'],
  ['gstFreeSales', 'Sales (GST-free)'],
  ['gst', 'GST collected (journal export)'],
  ['rounding', 'Cash rounding'],
  ['cash', 'Cash taken'],
  ['card', 'Card takings (clearing)'],
  ['transfer', 'Bank transfers'],
  ['ubereats', 'Uber Eats receivable'],
  ['doordash', 'DoorDash receivable'],
];

export interface DaySales {
  day: string;
  totalCents: number;
  gstCents: number;
  gstFreeCents: number;
  roundingCents: number;
  tenders: Partial<Record<(typeof TENDERS)[number], number>>;
}

export interface JournalLine {
  account: string;
  description: string;
  /** Positive is a debit, negative a credit. */
  amountCents: number;
  taxCode: 'GST' | 'FRE' | 'N-T';
  /** Xero's tax rate name. */
  xeroTax: 'GST on Income' | 'GST Free Income' | 'BAS Excluded';
}

/**
 * One day's sales as a balanced journal: takings by tender as debits;
 * sales ex GST, GST-free sales, GST and cash rounding as credits.
 * [xero] leaves GST out (Xero adds it to the "GST on Income" line, at 10%
 * of the line rounded to the cent) and puts any cent of difference into
 * rounding so the journal still balances.
 */
export function dayJournal(d: DaySales, codes: Codes, xero: boolean): JournalLine[] {
  const lines: JournalLine[] = [];
  let debits = 0;
  for (const t of TENDERS) {
    const v = d.tenders[t] ?? 0;
    if (!v) continue;
    debits += v;
    lines.push({ account: codes[t], description: `${t[0]!.toUpperCase()}${t.slice(1)} takings`, amountCents: v, taxCode: 'N-T', xeroTax: 'BAS Excluded' });
  }
  const taxable = d.totalCents - d.gstFreeCents;
  const ex = taxable - d.gstCents;
  const gst = xero ? Math.round(ex / 10) : d.gstCents;
  if (ex) lines.push({ account: codes.sales, description: 'Sales', amountCents: -ex, taxCode: 'GST', xeroTax: 'GST on Income' });
  if (d.gstFreeCents)
    lines.push({ account: codes.gstFreeSales, description: 'GST-free sales', amountCents: -d.gstFreeCents, taxCode: 'FRE', xeroTax: 'GST Free Income' });
  if (!xero && gst) lines.push({ account: codes.gst, description: 'GST on sales', amountCents: -gst, taxCode: 'N-T', xeroTax: 'BAS Excluded' });
  const rounding = debits - (ex + gst + d.gstFreeCents);
  if (rounding)
    lines.push({ account: codes.rounding, description: 'Cash rounding', amountCents: -rounding, taxCode: 'N-T', xeroTax: 'BAS Excluded' });
  return lines;
}

const dollars = (c: number) => (c / 100).toFixed(2);
/** A CSV row: text cells are made safe for spreadsheets; amounts we made are written as they are. */
const row = (cells: (string | { n: string })[]) => cells.map((c) => (typeof c === 'string' ? csvCell(c) : c.n)).join(',');
const auDate = (day: string) => `${day.slice(8, 10)}/${day.slice(5, 7)}/${day.slice(0, 4)}`;

export function xeroCsv(days: DaySales[], codes: Codes): string {
  const rows = [row(['*Narration', '*Date', 'Description', '*AccountCode', '*TaxRate', '*Amount', 'TrackingName1', 'TrackingOption1', 'TrackingName2', 'TrackingOption2'])];
  for (const d of days) {
    for (const l of dayJournal(d, codes, true)) {
      rows.push(row([`QuickPOS sales ${d.day}`, auDate(d.day), l.description, l.account, l.xeroTax, { n: dollars(l.amountCents) }, '', '', '', '']));
    }
  }
  return rows.join('\r\n') + '\r\n';
}

export function journalCsv(days: DaySales[], codes: Codes): string {
  const rows = [row(['Date', 'Memo', 'Account', 'Description', 'Debit', 'Credit', 'Tax code'])];
  for (const d of days) {
    for (const l of dayJournal(d, codes, false)) {
      rows.push(row([auDate(d.day), `QuickPOS sales ${d.day}`, l.account, l.description,
        { n: l.amountCents > 0 ? dollars(l.amountCents) : '' }, { n: l.amountCents < 0 ? dollars(-l.amountCents) : '' }, l.taxCode]));
    }
  }
  return rows.join('\r\n') + '\r\n';
}

/** Completed sales and refunds per day in the store's time zone. */
async function salesByDay(pool: pg.Pool, store: string, tz: string, from: string, to: string): Promise<DaySales[]> {
  const range = `s.store_id = $1 AND s.status IN ('completed', 'refund')
    AND s.created_at >= ($2::date)::timestamp AT TIME ZONE $4 AND s.created_at < ($3::date + 1)::timestamp AT TIME ZONE $4`;
  const args = [store, from, to, tz];
  const [totals, tenders] = await Promise.all([
    pool.query<{ day: string; total: string; gst: string; rounding: string; free: string }>(
      `SELECT to_char(s.created_at AT TIME ZONE $4, 'YYYY-MM-DD') AS day, sum(s.total_cents) AS total, sum(s.gst_cents) AS gst,
              sum(s.rounding_cents) AS rounding, coalesce(sum(l.free), 0) AS free
         FROM sales s LEFT JOIN LATERAL (
           SELECT sum(quantity * unit_price_cents) FILTER (WHERE gst_free) AS free FROM sale_lines WHERE sale_id = s.id) l ON true
        WHERE ${range} GROUP BY 1 ORDER BY 1`,
      args,
    ),
    pool.query<{ day: string; tender: string; amount: string }>(
      `SELECT to_char(s.created_at AT TIME ZONE $4, 'YYYY-MM-DD') AS day, p.tender, sum(p.amount_cents) AS amount
         FROM payments p JOIN sales s ON s.id = p.sale_id WHERE ${range} GROUP BY 1, 2`,
      args,
    ),
  ]);
  const days = totals.rows.map<DaySales>((r) => ({
    day: r.day,
    totalCents: Number(r.total),
    gstCents: Number(r.gst),
    gstFreeCents: Number(r.free),
    roundingCents: Number(r.rounding),
    tenders: {},
  }));
  for (const t of tenders.rows) {
    const d = days.find((x) => x.day === t.day);
    if (d && (TENDERS as readonly string[]).includes(t.tender)) d.tenders[t.tender as (typeof TENDERS)[number]] = Number(t.amount);
  }
  return days;
}

const LABEL_CSS = `<style>
.sheet{display:grid;grid-template-columns:repeat(3,63.5mm);grid-auto-rows:38.1mm;gap:0 2.5mm}
.label{border:1px dashed #cbd5e1;padding:2.5mm 3mm;overflow:hidden;display:flex;flex-direction:column;background:#fff;color:#000}
.label .nm{font-size:11pt;font-weight:600;line-height:1.15;max-height:2.3em;overflow:hidden}
.label .pr{font-size:24pt;font-weight:800;line-height:1.1;margin-top:1mm}.label .pr small{font-size:10pt;font-weight:600}
.label .sub{font-size:8.5pt}.label .bc{height:7mm;width:36mm;margin-top:auto}.label .code{font-size:7pt;letter-spacing:.5px}
@media print{header,.noprint,.notice{display:none!important}main{padding:0;max-width:none}body{background:#fff}.label{border-color:transparent}
@page{size:A4;margin:15mm 7mm}}
</style>`;

/**
 * Owner pages for running the shop day to day: supplier cost changes with
 * suggested prices, printable shelf labels, and the accounting export.
 */
export const shopRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    // ---- cost changes ------------------------------------------------------
    app.get('/owner/products/costs', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const q = req.query as Form;
      const days = z.coerce.number().int().min(1).max(365).catch(30).parse(q.days);
      const rows = await costChanges(pool, o.storeId, days, o.tz);
      const waiting = rows.filter((r) => r.suggest != null);
      const list = rows
        .map((r) => {
          const change = ((r.cost - r.previous) * 100) / Math.max(1, r.previous);
          const unit = r.kg ? '/kg' : '';
          return `<tr><td><a href="/owner/products/edit?id=${encodeURIComponent(r.id)}">${esc(r.name)}</a><div class="mute small" style="margin:0">${esc(r.at)}</div></td>
            <td class="n">${money(r.previous)}${unit} → ${money(r.cost)}${unit} <span class="${r.cost > r.previous ? 'bad' : 'ok'}">${change > 0 ? '+' : ''}${change.toFixed(1)}%</span></td>
            <td class="n">${money(r.price)}${unit}</td><td class="n">${pct(r.was)} → <span class="${r.now != null && r.was != null && r.now < r.was ? 'bad' : ''}">${pct(r.now)}</span></td>
            <td class="n">${r.suggest != null
              ? `<form class="inline" method="post" action="/owner/products/costs/apply"><input type="hidden" name="ids" value="${esc(r.id)}"><input type="hidden" name="days" value="${days}"><button type="submit">Use ${money(r.suggest)}${unit}</button></form>`
              : '<span class="mute">No change</span>'}</td></tr>`;
        })
        .join('');
      return shell(
        o,
        'products',
        'Cost changes',
        `${notice(q.saved ? `New price on ${q.saved}. Tills pick it up within seconds.` : undefined)}<section class="card"><h2>Supplier cost changes, last ${days} days (${rows.length})
            <a class="small" href="/owner/products">Back to products</a></h2>
          <p class="mute">When a delivery or an edit changes a cost, the product shows here. The suggested price keeps the margin it had before, rounded up to end in 9c. One tap sets it; tills pick it up within seconds.</p>
          ${waiting.length > 1 ? `<form method="post" action="/owner/products/costs/apply" class="actions" style="margin:0 0 12px"><input type="hidden" name="ids" value="${esc(waiting.map((r) => r.id).join(','))}"><input type="hidden" name="days" value="${days}"><button type="submit">Update all ${waiting.length} to the suggested price</button></form>` : ''}
          ${rows.length ? `<div class="scroll"><table><tr><th>Product</th><th class="n">Cost ex GST</th><th class="n">Price</th><th class="n">Margin</th><th class="n">Suggested price</th></tr>${list}</table></div>` : '<p class="mute">No cost changes in this time.</p>'}
        </section>`,
      );
    });

    /** Sets the suggested price on the listed products (one, or all waiting). */
    app.post('/owner/products/costs/apply', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const days = z.coerce.number().int().min(1).max(365).catch(30).parse(f.days);
      const want = new Set((f.ids ?? '').split(',').map((x) => x.trim()).filter(Boolean));
      // Prices are worked out again here, never taken from the form.
      const todo = (await costChanges(pool, o.storeId, days, o.tz)).filter((r) => want.has(r.id) && r.suggest != null);
      for (const r of todo) {
        await pool.query(
          `UPDATE products SET price_cents = $3, price_changed_at = clock_timestamp(), updated_at = clock_timestamp()
            WHERE id = $1 AND store_id = $2 AND price_cents = $4`,
          [r.id, o.storeId, r.suggest, r.price],
        );
      }
      req.log.info({ storeId: o.storeId, by: o.userId, products: todo.length }, 'suggested prices applied');
      const saved = todo.length === 1 ? todo[0]!.name : `${todo.length} products`;
      return reply.redirect(`/owner/products/costs?days=${days}&saved=${encodeURIComponent(saved)}`, 303);
    });

    // ---- shelf labels -------------------------------------------------------
    app.get('/owner/labels', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const f = req.query as Form;
      const q = qs(f.q);
      const category = qs(f.category);
      const changed = z.coerce.number().int().min(0).max(365).catch(7).parse(f.changed ?? '7');
      const [{ rows }, cats] = await Promise.all([
        pool.query<{ name: string; price_cents: string; member_price_cents: string | null; sold_by_weight: boolean; pack_units: number | null;
          code: string | null }>(
          `SELECT p.name, p.price_cents, p.member_price_cents, p.sold_by_weight, p.pack_units,
                  (SELECT code FROM barcodes b WHERE b.product_id = p.id ORDER BY length(code) DESC, code LIMIT 1) AS code
             FROM products p
            WHERE p.store_id = $1 AND p.active
              AND ($2 = '' OR p.name ILIKE '%' || $2 || '%' OR p.id IN (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $5))
              AND ($3 = '' OR lower(p.category) = lower($3))
              AND ($4 = 0 OR p.updated_at > now() - make_interval(days => $4))
            ORDER BY p.category NULLS LAST, p.name LIMIT 300`,
          [o.storeId, like(q), category, changed, q],
        ),
        pool.query<{ category: string }>(
          `SELECT DISTINCT category FROM products WHERE store_id = $1 AND active AND category IS NOT NULL ORDER BY category`,
          [o.storeId],
        ),
      ]);
      const labels = rows
        .map((r) => {
          const svg = r.code ? ean13Svg(r.code) : null;
          const each = r.pack_units ? ` · ${money(Math.round(Number(r.price_cents) / r.pack_units))} each` : '';
          return `<div class="label"><div class="nm">${esc(r.name)}</div>
            <div class="pr">${money(r.price_cents)}${r.sold_by_weight ? ' <small>per kg</small>' : ''}</div>
            <div class="sub">${r.member_price_cents ? `Members ${money(r.member_price_cents)}${r.sold_by_weight ? '/kg' : ''}` : ''}${r.pack_units ? `Pack of ${r.pack_units}${each}` : ''}</div>
            ${svg ?? ''}${r.code ? `<div class="code">${esc(r.code)}</div>` : ''}</div>`;
        })
        .join('');
      const opt = (v: number, t: string) => `<option value="${v}"${v === changed ? ' selected' : ''}>${t}</option>`;
      return shell(
        o,
        'products',
        'Shelf labels',
        `${LABEL_CSS}<form class="card row noprint" method="get" action="/owner/labels">
           <label>Search <input type="search" name="q" value="${esc(q)}" placeholder="Name or barcode"></label>
           <label>Category <select name="category"><option value="">All</option>${cats.rows.map((c) => `<option${c.category === category ? ' selected' : ''}>${esc(c.category)}</option>`).join('')}</select></label>
           <label>Changed <select name="changed">${opt(1, 'Today')}${opt(7, 'Last 7 days')}${opt(30, 'Last 30 days')}${opt(0, 'Any time')}</select></label>
           <button type="submit">Show</button>
         </form>
         <p class="mute noprint">${rows.length} label${rows.length === 1 ? '' : 's'}${rows.length === 300 ? ' (first 300)' : ''}. Print on A4 sheets of 21 labels (63.5 × 38.1 mm, such as Avery L7160) with your browser's Print, at 100% scale.</p>
         ${rows.length ? `<div class="sheet">${labels}</div>` : '<p class="mute">No products match.</p>'}`,
      );
    });

    // ---- accounting export ------------------------------------------------------
    async function codesOf(store: string): Promise<Codes> {
      const r = await pool.query<{ accounting: Record<string, unknown> }>(`SELECT accounting FROM stores WHERE id = $1`, [store]);
      return Codes.parse(r.rows[0]?.accounting ?? {});
    }

    app.get('/owner/accounting', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const f = req.query as Form;
      const today = (await pool.query<{ d: string; m: string }>(
        `SELECT to_char(now() AT TIME ZONE $1, 'YYYY-MM-DD') AS d,
                to_char(date_trunc('month', now() AT TIME ZONE $1), 'YYYY-MM-DD') AS m`,
        [o.tz],
      )).rows[0]!;
      let from = Day.catch(today.m).parse(f.from);
      let to = Day.catch(today.d).parse(f.to);
      if (from > to) [from, to] = [to, from];
      const codes = await codesOf(o.storeId);
      if (f.download === 'xero' || f.download === 'journal') {
        const days = await salesByDay(pool, o.storeId, o.tz, from, to);
        reply.type('text/csv; charset=utf-8');
        reply.header('content-disposition', `attachment; filename="quickpos-${f.download}-${from}-to-${to}.csv"`);
        return f.download === 'xero' ? xeroCsv(days, codes) : journalCsv(days, codes);
      }
      const range = `from=${from}&amp;to=${to}`;
      return shell(
        o,
        'reports',
        'Accounting export',
        `${notice(f.saved ? 'Account codes saved.' : undefined)}
        <form class="card row" method="get" action="/owner/accounting">
          <label>From <input type="date" name="from" value="${esc(from)}"></label>
          <label>To <input type="date" name="to" value="${esc(to)}"></label>
          <button type="submit">Set dates</button>
        </form>
        <section class="card"><h2>Download, ${esc(from)} to ${esc(to)}</h2>
          <div class="actions" style="margin-top:0">
            <a class="btn" href="/owner/accounting?${range}&amp;download=xero">Xero manual journal (CSV)</a>
            <a class="btn" href="/owner/accounting?${range}&amp;download=journal">Journal for MYOB and others (CSV)</a>
          </div>
          <p class="mute">One journal per trading day: takings by payment type, sales ex GST, GST-free sales, GST and cash rounding. In Xero, import it under Accounting, Manual journals, Import, then check the first one before posting. For MYOB, map the columns when you import a general journal. Ask your bookkeeper to confirm the account codes.</p>
        </section>
        <form class="card" method="post" action="/owner/accounting">
          <h2>Account codes</h2>
          <input type="hidden" name="from" value="${esc(from)}"><input type="hidden" name="to" value="${esc(to)}">
          <div class="fields">${CODE_LABELS.map(([k, label]) => `<label>${esc(label)}<input name="${k}" maxlength="20" value="${esc(codes[k])}"></label>`).join('')}</div>
          <div class="actions"><button type="submit">Save codes</button></div>
        </form>`,
      );
    });

    app.post('/owner/accounting', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const codes = Codes.parse(Object.fromEntries(CODE_LABELS.map(([k]) => [k, f[k] || undefined])));
      await pool.query(`UPDATE stores SET accounting = $2 WHERE id = $1`, [o.storeId, JSON.stringify(codes)]);
      req.log.info({ storeId: o.storeId, by: o.userId }, 'account codes saved');
      const from = Day.catch('').parse(f.from);
      const to = Day.catch('').parse(f.to);
      return reply.redirect(`/owner/accounting?saved=1${from && to ? `&from=${from}&to=${to}` : ''}`, 303);
    });
  };
