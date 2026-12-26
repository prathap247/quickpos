import { draftDueOrders } from './auto-orders.js';
import type pg from 'pg';
import { esc, money } from '../owner/html.js';
import type { Email, Mailer } from './email.js';
import { COVER_DAYS, qtyText, type StockLevel, stockLevels } from './stock-levels.js';
import { type AttentionItem, attentionItems } from '../owner/attention.js';

/** Products listed in one email at most; the rest are counted. */
const MAX_ROWS = 200;

const days = (d: number | null) => (d == null ? '' : d === 0 ? 'today' : d === 1 ? '1 day' : `${d} days`);

/**
 * The daily summary: what is out, then what is running low, grouped by
 * supplier so it reads like an order list.
 */
export function lowStockEmail(storeName: string, items: StockLevel[], stockUrl?: string): Omit<Email, 'to'> {
  const out = items.filter((i) => i.state === 'out');
  const low = items.filter((i) => i.state === 'low');
  const parts = [out.length && `${out.length} out of stock`, low.length && `${low.length} running low`].filter(Boolean);
  const subject = `${storeName}: ${parts.join(', ')}`;
  const sorted = [...out, ...low].sort(
    (a, b) => (a.supplier ?? '\uffff').localeCompare(b.supplier ?? '\uffff') || (a.state === b.state ? 0 : a.state === 'out' ? -1 : 1) || a.name.localeCompare(b.name),
  );
  const shown = sorted.slice(0, MAX_ROWS);
  const more = sorted.length - shown.length;
  const groups = new Map<string, StockLevel[]>();
  for (const i of shown) groups.set(i.supplier ?? 'No supplier', [...(groups.get(i.supplier ?? 'No supplier') ?? []), i]);

  const th = 'style="text-align:right;padding:6px 8px;border-bottom:1px solid #e4e7ec;color:#667085;font-size:13px"';
  const td = 'style="padding:6px 8px;border-bottom:1px solid #e4e7ec"';
  const tdn = 'style="padding:6px 8px;border-bottom:1px solid #e4e7ec;text-align:right"';
  const html = `<div style="font:15px/1.45 -apple-system,Segoe UI,Roboto,sans-serif;color:#1d2330;max-width:680px">
<h2 style="font-size:18px;margin:0 0 4px">${esc(storeName)}: ${esc(parts.join(', '))}</h2>
<p style="color:#667085;margin:0 0 16px">"Order" covers ${COVER_DAYS} days of recent sales plus the alert level. Check it before you order.</p>
${[...groups]
  .map(
    ([supplier, list]) => `<h3 style="font-size:15px;margin:16px 0 6px">${esc(supplier)}</h3>
<table style="border-collapse:collapse;width:100%;table-layout:fixed"><colgroup><col style="width:40%"><col style="width:15%"><col style="width:15%"><col style="width:15%"><col style="width:15%"></colgroup><tr><th ${th.replace('right', 'left')}>Product</th><th ${th}>On hand</th><th ${th}>Alert at</th><th ${th}>Runs out</th><th ${th}>Order</th></tr>
${list
  .map(
    (i) => `<tr><td ${td}>${esc(i.name)}${i.state === 'out' ? ' <b style="color:#b42318">Out</b>' : ''}</td><td ${tdn}>${esc(qtyText(i.onHand, i.kg))}</td><td ${tdn}>${esc(qtyText(i.alertAt, i.kg))}</td><td ${tdn}>${i.state === 'out' ? '' : esc(days(i.daysLeft))}</td><td ${tdn}><b>${esc(qtyText(i.suggest, i.kg))}</b></td></tr>`,
  )
  .join('\n')}</table>`,
  )
  .join('\n')}
${more ? `<p>And ${more} more.</p>` : ''}
${stockUrl ? `<p style="margin-top:20px"><a href="${esc(stockUrl)}" style="background:#0f6e56;color:#fff;padding:8px 14px;border-radius:8px;text-decoration:none">Open stock</a></p>` : ''}
<p style="color:#667085;font-size:13px;margin-top:20px">Sent by QuickPOS once a day. Change who gets it, or the time, on the owner Stock page.</p></div>`;

  const text = [
    `${storeName}: ${parts.join(', ')}`,
    '',
    ...[...groups].flatMap(([supplier, list]) => [
      supplier,
      ...list.map(
        (i) => `- ${i.name}${i.state === 'out' ? ' (OUT)' : ''}: ${qtyText(i.onHand, i.kg)} on hand, alert at ${qtyText(i.alertAt, i.kg)}${i.daysLeft == null || i.state === 'out' ? '' : `, runs out ${days(i.daysLeft)}`}, order ${qtyText(i.suggest, i.kg)}`,
      ),
      '',
    ]),
    more ? `And ${more} more.` : '',
    stockUrl ? `Open stock: ${stockUrl}` : '',
  ]
    .filter((l, n, a) => l !== '' || a[n - 1] !== '')
    .join('\n');
  return { subject, html, text };
}

export type AlertResult = { status: 'sent' | 'nothing' | 'failed' | 'test'; items: number; error?: string };

/** Yesterday's takings against the same weekday the week before. */
export interface Yesterday { day: string; sales: number; bills: number; prevSales: number; prevBills: number }

async function yesterday(pool: pg.Pool, storeId: string, now: Date): Promise<Yesterday> {
  const r = await pool.query<{ day: string; sales: string; bills: string; prev_sales: string; prev_bills: string }>(
    `WITH d AS (SELECT (($2::timestamptz AT TIME ZONE timezone)::date - 1) AS day, timezone AS tz FROM stores WHERE id = $1)
     SELECT to_char(d.day, 'Dy DD Mon') AS day,
            coalesce(sum(s.total_cents) FILTER (WHERE s.created_at >= d.day::timestamp AT TIME ZONE d.tz AND s.created_at < (d.day + 1)::timestamp AT TIME ZONE d.tz), 0) AS sales,
            count(*) FILTER (WHERE s.status = 'completed' AND s.created_at >= d.day::timestamp AT TIME ZONE d.tz AND s.created_at < (d.day + 1)::timestamp AT TIME ZONE d.tz) AS bills,
            coalesce(sum(s.total_cents) FILTER (WHERE s.created_at >= (d.day - 7)::timestamp AT TIME ZONE d.tz AND s.created_at < (d.day - 6)::timestamp AT TIME ZONE d.tz), 0) AS prev_sales,
            count(*) FILTER (WHERE s.status = 'completed' AND s.created_at >= (d.day - 7)::timestamp AT TIME ZONE d.tz AND s.created_at < (d.day - 6)::timestamp AT TIME ZONE d.tz) AS prev_bills
       FROM d LEFT JOIN sales s ON s.store_id = $1 AND s.status <> 'voided'
        AND s.created_at >= (d.day - 7)::timestamp AT TIME ZONE d.tz AND s.created_at < (d.day + 1)::timestamp AT TIME ZONE d.tz
      GROUP BY d.day`,
    [storeId, now.toISOString()],
  );
  const x = r.rows[0]!;
  return { day: x.day, sales: Number(x.sales), bills: Number(x.bills), prevSales: Number(x.prev_sales), prevBills: Number(x.prev_bills) };
}

const vs = (a: number, b: number) => (b ? ` (${a >= b ? '+' : '-'}${Math.abs(Math.round(((a - b) / b) * 100))}% on last week)` : '');

/** The top of the morning email: yesterday, then what needs the owner. Low stock follows. */
export function morningSummary(storeName: string, y: Yesterday, attention: AttentionItem[], baseUrl?: string): { html: string; text: string } {
  const link = (href: string) => (baseUrl ? `${baseUrl}${href}` : undefined);
  const html = `<div style="font:15px/1.45 -apple-system,Segoe UI,Roboto,sans-serif;color:#1d2330;max-width:680px">
<h2 style="font-size:18px;margin:0 0 4px">${esc(storeName)}: good morning</h2>
<p style="margin:0 0 12px"><b>Yesterday (${esc(y.day)})</b>: ${money(y.sales)} from ${y.bills} customer${y.bills === 1 ? '' : 's'}${esc(vs(y.sales, y.prevSales))}.</p>
${attention.length
  ? `<p style="margin:0 0 4px"><b>Needs your attention</b></p><ul style="margin:0 0 16px;padding-left:20px">${attention
      .map((i) => `<li style="margin:0 0 4px;color:${i.tone === 'bad' ? '#b42318' : '#1d2330'}">${link(i.href) ? `<a href="${esc(link(i.href))}" style="color:inherit">${esc(i.text)}</a>` : esc(i.text)}</li>`)
      .join('')}</ul>`
  : '<p style="margin:0 0 16px;color:#1f7a5a"><b>All clear.</b> Nothing needs you this morning.</p>'}</div>`;
  const text = [
    `${storeName}: good morning`,
    '',
    `Yesterday (${y.day}): ${money(y.sales)} from ${y.bills} customer${y.bills === 1 ? '' : 's'}${vs(y.sales, y.prevSales)}.`,
    '',
    ...(attention.length ? ['Needs your attention:', ...attention.map((i) => `- ${i.text}${link(i.href) ? ` (${link(i.href)})` : ''}`)] : ['All clear. Nothing needs you this morning.']),
    '',
  ].join('\n');
  return { html, text };
}

/**
 * The owner's morning email: yesterday's takings, what needs them (cash
 * short, cost rises to price, offers ending, money owed, quiet tills), then
 * what is out or running low as an order list. Sent every morning so the
 * owner need not open the site to know the shop is fine. Logged.
 */
export async function sendLowStockAlert(
  pool: pg.Pool,
  mailer: Mailer,
  storeId: string,
  opts: { test?: boolean; publicUrl?: string; now?: Date } = {},
): Promise<AlertResult> {
  const s = (await pool.query<{ name: string; alert_emails: string[]; timezone: string }>(`SELECT name, alert_emails, timezone FROM stores WHERE id = $1`, [storeId])).rows[0];
  if (!s || s.alert_emails.length === 0) return { status: 'nothing', items: 0 };
  const items = (await stockLevels(pool, storeId)).filter((i) => i.state !== 'ok');
  const base = opts.publicUrl?.replace(/\/+$/, '');
  const url = base ? `${base}/owner/stock?show=low` : undefined;
  // Low and out are listed in full below; the rest of the attention list goes on top.
  const attention = (await attentionItems(pool, storeId, s.timezone)).filter((i) => i.href !== '/owner/stock?show=low');
  const top = morningSummary(s.name, await yesterday(pool, storeId, opts.now ?? new Date()), attention, base);
  const low = items.length ? lowStockEmail(s.name, items, url) : undefined;
  const subject = `${s.name}: ${[
    low ? low.subject.slice(s.name.length + 2) : 'stock is fine',
    attention.length ? `${attention.length} thing${attention.length === 1 ? '' : 's'} to check` : '',
  ].filter(Boolean).join(', ')}${opts.test ? ' (test)' : ''}`;
  const mail = { subject, html: top.html + (low?.html ?? ''), text: top.text + (low?.text ?? 'Nothing is out of stock or running low.') };
  let result: AlertResult;
  try {
    await mailer.send({ to: s.alert_emails, ...mail });
    result = { status: opts.test ? 'test' : 'sent', items: items.length };
  } catch (e) {
    result = { status: 'failed', items: items.length, error: e instanceof Error ? e.message.slice(0, 500) : 'failed' };
  }
  await pool.query(`INSERT INTO alert_log (store_id, recipients, items, status, error) VALUES ($1, $2, $3, $4, $5)`, [
    storeId, s.alert_emails, result.items, result.status, result.error ?? null,
  ]);
  return result;
}

/**
 * Sends today's summary for every store whose local alert hour has passed
 * and that has not had one today. Claiming the day first means two servers
 * (or a restart) never send twice.
 */
export async function runDueAlerts(pool: pg.Pool, mailer: Mailer, publicUrl?: string, now = new Date()): Promise<string[]> {
  const due = await pool.query<{ id: string }>(
    `UPDATE stores SET alert_last_sent_on = ($1::timestamptz AT TIME ZONE timezone)::date
      WHERE cardinality(alert_emails) > 0
        AND extract(hour FROM $1::timestamptz AT TIME ZONE timezone) >= alert_hour
        AND (alert_last_sent_on IS NULL OR alert_last_sent_on < ($1::timestamptz AT TIME ZONE timezone)::date)
      RETURNING id`,
    [now.toISOString()],
  );
  // One store's problem (bad data, database hiccup) must not stop the others:
  // their day is already claimed, so a skipped store would get no email today.
  const sent: string[] = [];
  for (const { id } of due.rows) {
    try {
      await sendLowStockAlert(pool, mailer, id, { publicUrl, now });
      sent.push(id);
    } catch (e) {
      console.error(`low stock email for store ${id} failed:`, e instanceof Error ? e.message : e);
      await pool
        .query(`INSERT INTO alert_log (store_id, recipients, items, status, error) VALUES ($1, '{}', 0, 'failed', $2)`, [
          id,
          (e instanceof Error ? e.message : String(e)).slice(0, 500),
        ])
        .catch(() => {});
    }
  }
  return sent;
}

/**
 * Checks every few minutes: drafts supplier orders that are due (always),
 * then sends due morning emails (when email is set up), so the email lists
 * the new drafts. Returns a stop function.
 */
export function startAlertScheduler(
  pool: pg.Pool,
  mailer: Mailer | undefined,
  log: { error: (o: object, msg: string) => void; info: (o: object, msg: string) => void },
  publicUrl?: string,
  everyMs = 5 * 60_000,
): () => void {
  let running = false;
  const tick = async () => {
    if (running) return;
    running = true;
    try {
      const drafted = await draftDueOrders(pool);
      if (drafted.length) log.info({ orders: drafted }, 'supplier orders drafted');
    } catch (e) {
      log.error({ err: e }, 'supplier order drafting failed');
    }
    try {
      if (mailer) {
        const sent = await runDueAlerts(pool, mailer, publicUrl);
        if (sent.length) log.info({ stores: sent }, 'low stock emails sent');
      }
    } catch (e) {
      log.error({ err: e }, 'low stock email run failed');
    } finally {
      running = false;
    }
  };
  const first = setTimeout(tick, 30_000);
  const timer = setInterval(tick, everyMs);
  timer.unref();
  first.unref();
  return () => {
    clearTimeout(first);
    clearInterval(timer);
  };
}
