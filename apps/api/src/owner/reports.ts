import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { esc, money } from './html.js';
import { guard, shell } from './backoffice.js';

const Day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const Kind = z.enum(['product', 'category', 'hour', 'gst']);
type Kind = z.infer<typeof Kind>;

/** Text for one CSV cell; a leading = + - @ is quoted so spreadsheets do not run it. */
export function csvCell(v: unknown): string {
  let s = String(v ?? '');
  if (/^[=+\-@\t\r]/.test(s)) s = `'${s}`;
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}
const dollars = (c: number | string | null | undefined) => (Number(c ?? 0) / 100).toFixed(2);

interface Line {
  key: string;
  qty: string;
  sales: string;
  gst: string;
  cost: string;
}

/**
 * Sales reports for a date range in the store's time zone: by product, by
 * category, by hour of day, and a GST summary for the BAS. Refunds count
 * against sales. Line GST is the line's share (price / 11), so totals can
 * differ by a cent or two from receipts, which work GST out per sale.
 */
export const reportRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    app.get('/owner/reports', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const q = req.query as Record<string, string | undefined>;
      const today = (await pool.query<{ d: string; m: string }>(
        `SELECT to_char(now() AT TIME ZONE $1, 'YYYY-MM-DD') AS d, to_char(date_trunc('month', now() AT TIME ZONE $1), 'YYYY-MM-DD') AS m`,
        [o.tz],
      )).rows[0]!;
      let from = Day.catch(today.m).parse(q.from);
      let to = Day.catch(today.d).parse(q.to);
      if (from > to) [from, to] = [to, from];
      const kind = Kind.catch('product').parse(q.by);

      const range = `s.store_id = $1 AND s.status IN ('completed', 'refund')
        AND s.created_at >= ($2::date)::timestamp AT TIME ZONE $4 AND s.created_at < ($3::date + 1)::timestamp AT TIME ZONE $4`;
      const args = [o.storeId, from, to, o.tz];
      const group: Record<Exclude<Kind, 'gst'>, string> = {
        product: `coalesce(p.name, l.name)`,
        category: `coalesce(p.category, 'No category')`,
        hour: `to_char(s.created_at AT TIME ZONE $4, 'HH24') || ':00'`,
      };

      const gst = (
        await pool.query<Record<string, string>>(
          `SELECT coalesce(sum(s.total_cents), 0) AS total,
                  coalesce(sum(s.gst_cents), 0) AS gst,
                  coalesce(sum(l.free), 0) AS gst_free,
                  count(*) FILTER (WHERE s.status = 'completed') AS sales,
                  coalesce(-sum(s.total_cents) FILTER (WHERE s.status = 'refund'), 0) AS refunds
             FROM sales s LEFT JOIN LATERAL (
               SELECT sum(quantity * unit_price_cents) FILTER (WHERE gst_free) AS free FROM sale_lines WHERE sale_id = s.id) l ON true
            WHERE ${range}`,
          args,
        )
      ).rows[0]!;

      const lines =
        kind === 'gst'
          ? []
          : (
              await pool.query<Line>(
                `SELECT ${group[kind]} AS key, sum(l.quantity) AS qty, sum(l.quantity * l.unit_price_cents) AS sales,
                        sum(CASE WHEN l.gst_free THEN 0 ELSE round(l.quantity * l.unit_price_cents / 11.0) END) AS gst,
                        sum(l.quantity * l.cost_cents) AS cost
                   FROM sale_lines l JOIN sales s ON s.id = l.sale_id LEFT JOIN products p ON p.id = l.product_id
                  WHERE ${range}
                  GROUP BY 1 ORDER BY ${kind === 'hour' ? '1' : 'sales DESC'} LIMIT 2000`,
                args,
              )
            ).rows;

      const profit = (r: Line) => Number(r.sales) - Number(r.gst) - Number(r.cost);
      const margin = (r: Line) => {
        const ex = Number(r.sales) - Number(r.gst);
        return ex ? `${((profit(r) * 100) / ex).toFixed(1)}%` : '';
      };
      const label = { product: 'Product', category: 'Category', hour: 'Hour' } as const;

      if (q.download === '1') {
        const rows =
          kind === 'gst'
            ? [
                ['Field', 'Amount'],
                ['G1 Total sales (incl GST)', dollars(gst.total)],
                ['G3 GST-free sales', dollars(gst.gst_free)],
                ['1A GST on sales', dollars(gst.gst)],
              ]
            : [
                [label[kind], 'Quantity', 'Sales incl GST', 'GST', 'Cost ex GST', 'Profit ex GST', 'Margin'],
                ...lines.map((r) => [r.key, r.qty, dollars(r.sales), dollars(r.gst), dollars(r.cost), dollars(profit(r)), margin(r)]),
              ];
        reply.type('text/csv; charset=utf-8');
        reply.header('content-disposition', `attachment; filename="quickpos-${kind}-${from}-to-${to}.csv"`);
        return rows.map((r) => r.map(csvCell).join(',')).join('\r\n') + '\r\n';
      }

      const tab = (k: Kind, text: string) =>
        `<a href="/owner/reports?by=${k}&amp;from=${from}&amp;to=${to}"${k === kind ? ' aria-current="page"' : ''}>${text}</a>`;
      const totalLine = lines.reduce(
        (a, r) => ({ key: 'Total', qty: String(Number(a.qty) + Number(r.qty)), sales: String(Number(a.sales) + Number(r.sales)), gst: String(Number(a.gst) + Number(r.gst)), cost: String(Number(a.cost) + Number(r.cost)) }),
        { key: 'Total', qty: '0', sales: '0', gst: '0', cost: '0' } as Line,
      );
      const row = (r: Line, strong = false) => {
        const td = (v: string, n = true) => `<td${n ? ' class="n"' : ''}>${strong ? `<b>${v}</b>` : v}</td>`;
        return `<tr>${td(esc(r.key), false)}${td(esc(r.qty))}${td(money(r.sales))}${td(money(r.gst))}${td(money(r.cost))}${td(money(profit(r)))}${td(margin(r))}</tr>`;
      };
      const maxHour = Math.max(1, ...lines.map((r) => Number(r.sales)));
      const body =
        kind === 'gst'
          ? `<section class="card"><h2>GST for your BAS, ${esc(from)} to ${esc(to)}</h2>
              <table><tr><th>BAS label</th><th class="n">Amount</th></tr>
                <tr><td>G1 Total sales (including GST)</td><td class="n">${money(gst.total)}</td></tr>
                <tr><td>G3 GST-free sales</td><td class="n">${money(gst.gst_free)}</td></tr>
                <tr><td>1A GST on sales</td><td class="n">${money(gst.gst)}</td></tr></table>
              <p class="mute">Refunds are already taken off. Check with your accountant before lodging; purchases (1B) are not in QuickPOS.</p></section>`
          : `<section class="card"><h2>By ${label[kind].toLowerCase()}, ${esc(from)} to ${esc(to)}</h2>
              ${lines.length ? `<div class="scroll"><table><tr><th>${label[kind]}</th><th class="n">Qty</th><th class="n">Sales</th><th class="n">GST</th><th class="n">Cost</th><th class="n">Profit ex GST</th><th class="n">Margin</th></tr>
                ${lines.map((r) => (kind === 'hour' ? row(r).replace('</td>', ` <span class="mute">${'▇'.repeat(Math.max(1, Math.round((Number(r.sales) / maxHour) * 12)))}</span></td>`) : row(r))).join('')}${row(totalLine, true)}</table></div>` : '<p class="mute">No sales in these dates.</p>'}
            </section>`;

      return shell(
        o,
        'reports',
        'Reports',
        `<form class="card row" method="get" action="/owner/reports">
           <input type="hidden" name="by" value="${kind}">
           <label>From <input type="date" name="from" value="${esc(from)}"></label>
           <label>To <input type="date" name="to" value="${esc(to)}"></label>
           <button type="submit">Show</button>
           <a class="btn" href="/owner/reports?by=${kind}&amp;from=${from}&amp;to=${to}&amp;download=1">Download CSV</a>
           <a class="btn" href="/owner/accounting?from=${from}&amp;to=${to}">Xero and MYOB export</a>
         </form>
         <div class="tiles">
           <div class="tile"><b>${money(gst.total)}</b><span>Net sales</span></div>
           <div class="tile"><b>${esc(gst.sales)}</b><span>Transactions</span></div>
           <div class="tile"><b>${money(gst.refunds)}</b><span>Refunds</span></div>
           <div class="tile"><b>${money(gst.gst)}</b><span>GST collected</span></div>
         </div>
         <nav style="margin-bottom:12px">${tab('product', 'By product')}${tab('category', 'By category')}${tab('hour', 'By hour')}${tab('gst', 'GST (BAS)')}</nav>
         ${body}`,
      );
    });
  };
