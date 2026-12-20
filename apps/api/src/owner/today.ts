import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { esc, money } from './html.js';
import { guard, shell } from './backoffice.js';
import { attentionCard, attentionItems } from './attention.js';

const ago = (minutes: number) =>
  minutes < 1 ? 'just now' : minutes < 60 ? `${minutes} min ago` : `${Math.floor(minutes / 60)}h ${minutes % 60}m ago`;

/**
 * GET /owner/today: the shop right now. Sales so far against the same time
 * last week, what needs the owner, hour by hour, and what each till is doing. Refreshes itself every minute (no scripts).
 */
export const todayRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    app.get('/owner/today', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;

      // Today so far, and last week's same weekday up to the same time of day.
      const span = `($2::timestamp AT TIME ZONE $3)`;
      const now = (await pool.query<{ day: string; time: string; hour: number; start: string }>(
        `SELECT to_char(now() AT TIME ZONE $1, 'YYYY-MM-DD') AS day, to_char(now() AT TIME ZONE $1, 'HH24:MI') AS time,
                extract(hour FROM now() AT TIME ZONE $1)::int AS hour, date_trunc('day', now() AT TIME ZONE $1)::text AS start`,
        [o.tz],
      )).rows[0]!;
      const args = [o.storeId, now.start, o.tz];
      const sums = `count(*) FILTER (WHERE status = 'completed') AS bills,
              coalesce(sum(total_cents) FILTER (WHERE status <> 'voided'), 0) AS sales,
              coalesce(sum((SELECT sum(l.quantity) FROM sale_lines l WHERE l.sale_id = sales.id)) FILTER (WHERE status = 'completed'), 0) AS items`;

      const [attention, today, lastWeek, hours, tills] = await Promise.all([
        attentionItems(pool, o.storeId, o.tz),
        pool.query<{ bills: string; sales: string; items: string }>(
          `SELECT ${sums} FROM sales WHERE store_id = $1 AND created_at >= ${span} AND created_at <= now()`,
          args,
        ),
        pool.query<{ bills: string; sales: string; items: string }>(
          `SELECT ${sums} FROM sales WHERE store_id = $1 AND created_at >= ${span} - interval '7 days' AND created_at <= now() - interval '7 days'`,
          args,
        ),
        pool.query<{ hour: number; today: string; prev: string }>(
          `SELECT extract(hour FROM created_at AT TIME ZONE $3)::int AS hour,
                  coalesce(sum(total_cents) FILTER (WHERE created_at >= ${span}), 0) AS today,
                  coalesce(sum(total_cents) FILTER (WHERE created_at < ${span}), 0) AS prev
             FROM sales
            WHERE store_id = $1 AND status <> 'voided'
              AND ((created_at >= ${span} AND created_at < ${span} + interval '1 day')
                OR (created_at >= ${span} - interval '7 days' AND created_at < ${span} - interval '6 days'))
            GROUP BY 1 ORDER BY 1`,
          args,
        ),
        pool.query<{ register_id: string; device: string | null; staff: string | null; bills: string; sales: string; last_at: string; mins: number; seen: string | null }>(
          `SELECT s.register_id, d.name AS device,
                  (array_agg(s.staff_name ORDER BY s.created_at DESC) FILTER (WHERE s.staff_name IS NOT NULL))[1] AS staff,
                  count(*) FILTER (WHERE s.status = 'completed') AS bills,
                  coalesce(sum(s.total_cents) FILTER (WHERE s.status <> 'voided'), 0) AS sales,
                  to_char(max(s.created_at) AT TIME ZONE $3, 'HH24:MI') AS last_at,
                  floor(extract(epoch FROM now() - max(s.created_at)) / 60)::int AS mins,
                  to_char(max(d.last_seen_at) AT TIME ZONE $3, 'HH24:MI') AS seen
             FROM sales s LEFT JOIN devices d ON d.id = s.device_id AND d.store_id = s.store_id
            WHERE s.store_id = $1 AND s.created_at >= ${span}
            GROUP BY s.register_id, d.name ORDER BY max(s.created_at) DESC`,
          args,
        ),
      ]);

      const t = today.rows[0]!;
      const p = lastWeek.rows[0]!;
      const bills = Number(t.bills);
      const change = (a: number, b: number) => {
        if (!b) return '';
        const pct = Math.round(((a - b) / b) * 100);
        return ` <small class="${pct >= 0 ? 'ok' : 'bad'}">${pct >= 0 ? '▲' : '▼'} ${Math.abs(pct)}%</small>`;
      };
      const tile = (label: string, value: string) => `<div class="tile"><b>${value}</b><span>${esc(label)}</span></div>`;

      // Hours from the first with sales (today or last week) to now.
      const byHour = new Map(hours.rows.map((h) => [h.hour, h]));
      const first = Math.min(now.hour, ...hours.rows.map((h) => h.hour));
      const last = Math.max(now.hour, ...hours.rows.filter((h) => Number(h.today) !== 0).map((h) => h.hour));
      const top = Math.max(1, ...hours.rows.flatMap((h) => [Number(h.today), Number(h.prev)]));
      const width = (c: string | number) => `${Math.max(0, (Number(c) / top) * 100).toFixed(1)}%`;
      const hourRows: string[] = [];
      for (let h = first; h <= last; h++) {
        const r = byHour.get(h);
        const label = `${((h + 11) % 12) + 1}${h < 12 ? 'am' : 'pm'}`;
        hourRows.push(`<tr${h === now.hour ? ' class="now"' : ''}><td class="mute">${label}</td>
          <td style="width:100%"><div class="bar" style="width:${width(r?.today ?? 0)}" title="Today ${money(r?.today ?? 0)}"></div><div class="bar prev" style="width:${width(r?.prev ?? 0)}" title="Last week ${money(r?.prev ?? 0)}"></div></td>
          <td class="n">${money(r?.today ?? 0)}<div class="mute small" style="margin:0">${money(r?.prev ?? 0)}</div></td></tr>`);
      }
      const anyHour = hours.rows.length > 0;

      const tillRows = tills.rows
        .map((r) => {
          const live = r.mins < 10;
          return `<tr><td><b>${esc(r.device ?? `Till …${r.register_id.slice(-4)}`)}</b></td>
            <td>${esc(r.staff ?? '–')}</td>
            <td style="white-space:nowrap"><span class="tag ${live ? 'live' : 'quiet'}">${live ? 'Serving' : 'Quiet'}</span><div class="mute small" style="margin:4px 0 0">Last bill ${esc(r.last_at)} · ${ago(r.mins)}</div></td>
            <td class="n">${esc(r.bills)}</td><td class="n">${money(r.sales)}</td></tr>`;
        })
        .join('');

      return reply.type('text/html').send(
        shell(
          o,
          'today',
          'Today',
          `<p class="mute" style="margin:0 0 16px">Live at ${esc(now.time)}. This page updates every minute. ▲▼ compare with the same time last ${new Date(`${now.day}T12:00:00Z`).toLocaleDateString('en-AU', { weekday: 'long', timeZone: 'UTC' })}.</p>
          <div class="tiles">
            ${tile('Sales so far', money(t.sales) + change(Number(t.sales), Number(p.sales)))}
            ${tile('Customers', esc(t.bills) + change(bills, Number(p.bills)))}
            ${tile('Average bill', money(bills ? Math.round(Number(t.sales) / bills) : 0))}
            ${tile('Items sold', esc(t.items) + change(Number(t.items), Number(p.items)))}
          </div>
          ${attentionCard(attention)}
          <section class="card"><h2>Tills right now</h2>
            ${tills.rows.length ? `<div class="scroll"><table><tr><th>Till</th><th>Cashier</th><th>Status</th><th class="n">Customers</th><th class="n">Sales</th></tr>${tillRows}</table></div>
              <p class="mute small">Serving means a bill in the last 10 minutes. A till shows here once it sends a bill today; offline tills catch up when they reconnect.</p>` : '<p class="mute">No bills yet today.</p>'}
          </section>
          <section class="card"><h2>Hour by hour <span class="mute small"><span class="key"></span>Today <span class="key prev" style="margin-left:10px"></span>Same day last week</span></h2>
            ${anyHour ? `<div class="scroll"><table class="hours">${hourRows.join('')}</table></div>` : '<p class="mute">No sales today or on this day last week yet.</p>'}
          </section>`,
          undefined,
          60,
        ),
      );
    });
  };
