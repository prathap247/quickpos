import type { FastifyPluginAsync, FastifyReply, FastifyRequest } from 'fastify';
import type pg from 'pg';
import { randomBytes } from 'node:crypto';
import { z } from 'zod';
import { hashKey, verifyPassword } from '../auth/crypto.js';
import { DUMMY_HASH, LoginLimiter } from '../auth/routes.js';
import { backOfficeRoutes } from './backoffice.js';
import { esc, money, page } from './html.js';
import { shopRoutes } from './shop.js';
import { orderRoutes } from './orders.js';
import { reportRoutes } from './reports.js';

/**
 * Owner web page: GET /owner. Plain server-rendered HTML, no scripts.
 * Sign-in sets an HttpOnly, SameSite=Strict cookie scoped to /owner; only
 * the token's SHA-256 is stored. Every query is limited to the owner's store.
 */
const COOKIE = 'qp_owner';
const SESSION_HOURS = 12;

export interface Owner {
  userId: string;
  name: string;
  storeId: string;
  storeName: string;
  tz: string;
}

function readCookie(req: FastifyRequest, name: string): string | undefined {
  for (const part of (req.headers.cookie ?? '').split(';')) {
    const [k, ...v] = part.trim().split('=');
    if (k === name) return decodeURIComponent(v.join('='));
  }
  return undefined;
}

function setCookie(req: FastifyRequest, reply: FastifyReply, value: string, maxAge: number) {
  const secure = req.protocol === 'https' ? '; Secure' : '';
  reply.header(
    'set-cookie',
    `${COOKIE}=${encodeURIComponent(value)}; Path=/owner; HttpOnly; SameSite=Strict; Max-Age=${maxAge}${secure}`,
  );
}

/**
 * A form post must come from this site. SameSite=Strict covers most browsers;
 * this also checks Origin, or Sec-Fetch-Site when the browser sends "null".
 */
export function sameOrigin(req: FastifyRequest): boolean {
  const origin = req.headers.origin;
  if (origin && origin !== 'null') {
    try {
      return new URL(origin).host === req.host;
    } catch {
      return false;
    }
  }
  const site = req.headers['sec-fetch-site'];
  return site === undefined || site === 'same-origin' || site === 'none';
}

/** The signed-in owner, or undefined. */
export async function ownerOf(pool: pg.Pool, req: FastifyRequest): Promise<Owner | undefined> {
  const token = readCookie(req, COOKIE);
  if (!token) return undefined;
  const r = await pool.query<{ user_id: string; name: string; store_id: string; store_name: string; timezone: string }>(
    `SELECT u.id AS user_id, u.name, s.id AS store_id, s.name AS store_name, s.timezone
     FROM owner_sessions o JOIN users u ON u.id = o.user_id JOIN stores s ON s.id = u.store_id
     WHERE o.token_hash = $1 AND o.expires_at > now()`,
    [hashKey(token)],
  );
  const o = r.rows[0];
  return o && { userId: o.user_id, name: o.name, storeId: o.store_id, storeName: o.store_name, tz: o.timezone };
}

const DateParam = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);

export const ownerRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    const limiter = new LoginLimiter();

    app.addContentTypeParser('application/x-www-form-urlencoded', { parseAs: 'string', bodyLimit: 10_000 }, (_req, body, done) => {
      done(null, Object.fromEntries(new URLSearchParams(body as string)));
    });

    app.addHook('onSend', async (_req, reply, payload) => {
      reply.header('cache-control', 'no-store');
      reply.header('x-frame-options', 'DENY');
      reply.header('referrer-policy', 'same-origin');
      reply.header(
        'content-security-policy',
        "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'",
      );
      return payload;
    });

    const owner = (req: FastifyRequest) => ownerOf(pool, req);

    const loginPage = (error?: string, email = '') =>
      page(
        'QuickPOS owner sign-in',
        `<form class="login card" method="post" action="/owner/login">
          <h2>QuickPOS owner sign-in</h2>
          <label for="email">Email</label><input id="email" name="email" type="email" autocomplete="username" required value="${esc(email)}">
          <label for="password">Password</label><input id="password" name="password" type="password" autocomplete="current-password" required>
          <button type="submit">Sign in</button>
          ${error ? `<p class="err" role="alert">${esc(error)}</p>` : ''}
        </form>`,
      );

    app.get('/owner', async (req, reply) => {
      const o = await owner(req);
      reply.type('text/html; charset=utf-8');
      if (!o) return loginPage();
      const q = req.query as { date?: string };
      const date = DateParam.safeParse(q.date).success ? q.date! : undefined;
      return dashboard(pool, o, date);
    });

    app.get('/owner/stock', async (req, reply) => {
      const o = await owner(req);
      if (!o) return reply.redirect('/owner', 303);
      const query = req.query as { q?: unknown; show?: unknown; saved?: unknown };
      const q = z.string().trim().max(100).catch('').parse(query.q);
      const show = z.enum(['all', 'low', 'out']).catch('all').parse(query.show);
      reply.type('text/html; charset=utf-8');
      return stockPage(pool, o, q, show, query.saved === '1');
    });

    app.post('/owner/settings/low-stock', async (req, reply) => {
      const o = await owner(req);
      if (!o || !sameOrigin(req)) return reply.redirect('/owner', 303);
      const v = z.coerce.number().int().min(0).max(100_000).safeParse((req.body as { lowStockDefault?: unknown })?.lowStockDefault);
      if (!v.success) return reply.redirect('/owner/stock', 303);
      await pool.query(`UPDATE stores SET low_stock_default = $2 WHERE id = $1`, [o.storeId, v.data]);
      req.log.info({ storeId: o.storeId, by: o.userId, lowStockDefault: v.data }, 'low stock default changed');
      return reply.redirect('/owner/stock?saved=1', 303);
    });

    app.post('/owner/login', async (req, reply) => {
      reply.type('text/html; charset=utf-8');
      if (!sameOrigin(req)) return reply.code(403).send(loginPage('Please sign in from this page.'));
      const body = z
        .object({ email: z.string().trim().min(3).max(200), password: z.string().min(1).max(200) })
        .safeParse(req.body);
      if (!body.success) return reply.code(400).send(loginPage('Enter your email and password.'));
      const { email, password } = body.data;
      const keys = [`owner-e:${email.toLowerCase()}`, `owner-ip:${req.ip}`];
      if (limiter.blocked(keys)) return reply.code(429).send(loginPage('Too many attempts. Try again in 15 minutes.', email));
      const u = (
        await pool.query<{ id: string; password_hash: string }>(
          `SELECT id, password_hash FROM users WHERE lower(email) = lower($1)`,
          [email],
        )
      ).rows[0];
      const ok = await verifyPassword(password, u?.password_hash ?? DUMMY_HASH);
      if (!u || !ok) {
        limiter.fail(keys);
        return reply.code(401).send(loginPage('Email or password is wrong.', email));
      }
      limiter.clear(keys);
      const token = randomBytes(32).toString('base64url');
      await pool.query(`DELETE FROM owner_sessions WHERE expires_at < now()`);
      await pool.query(
        `INSERT INTO owner_sessions (token_hash, user_id, expires_at) VALUES ($1, $2, now() + make_interval(hours => $3))`,
        [hashKey(token), u.id, SESSION_HOURS],
      );
      setCookie(req, reply, token, SESSION_HOURS * 3600);
      return reply.redirect('/owner', 303);
    });

    app.post('/owner/logout', async (req, reply) => {
      const token = readCookie(req, COOKIE);
      if (token && sameOrigin(req)) await pool.query(`DELETE FROM owner_sessions WHERE token_hash = $1`, [hashKey(token)]);
      setCookie(req, reply, '', 0);
      return reply.redirect('/owner', 303);
    });

    app.register(backOfficeRoutes(pool));
    app.register(reportRoutes(pool));
    app.register(orderRoutes(pool));
    app.register(shopRoutes(pool));

    app.post('/owner/devices/:id/block', async (req, reply) => {
      const o = await owner(req);
      if (!o || !sameOrigin(req)) return reply.redirect('/owner', 303);
      const { id } = req.params as { id: string };
      await pool.query(
        `UPDATE devices SET revoked_at = now() WHERE id = $1 AND store_id = $2 AND revoked_at IS NULL`,
        [id, o.storeId],
      );
      req.log.info({ deviceId: id, storeId: o.storeId, by: o.userId }, 'device blocked from owner page');
      return reply.redirect('/owner#tills', 303);
    });
  };

const NAV = [
  ['sales', '/owner', 'Sales'],
  ['stock', '/owner/stock', 'Stock'],
  ['products', '/owner/products', 'Products'],
  ['offers', '/owner/offers', 'Offers'],
  ['members', '/owner/members', 'Members'],
  ['reports', '/owner/reports', 'Reports'],
  ['orders', '/owner/orders', 'Orders'],
] as const;
export type NavItem = (typeof NAV)[number][0];

export const nav = (on: NavItem) =>
  `<nav>${NAV.map(([k, href, label]) => `<a href="${href}"${on === k ? ' aria-current="page"' : ''}>${label}</a>`).join('')}</nav>`;

export const signOut = (o: Owner) =>
  `<a class="btn" href="/owner/account">Account</a><form method="post" action="/owner/logout"><button class="ghost" type="submit">Sign out ${esc(o.name)}</button></form>`;

const REASON: Record<string, string> = { receive: 'Delivery', adjust: 'Adjustment', stocktake: 'Stocktake', sale: 'Sale', refund: 'Refund' };

export type StockFilter = 'all' | 'low' | 'out';

/** A stock quantity: units, or grams shown as kg for weighed products. */
export const qtyText = (n: number, kg: boolean) => (kg ? `${(n / 1000).toFixed(3)} kg` : String(n));

/**
 * Stock on hand for every active product (lowest first), what is running low
 * (at or below the product's alert level, or the store default) and out, and
 * the latest stock changes made on tills.
 */
async function stockPage(pool: pg.Pool, o: Owner, q: string, show: StockFilter, saved = false): Promise<string> {
  const def = (await pool.query<{ d: number }>(`SELECT low_stock_default AS d FROM stores WHERE id = $1`, [o.storeId])).rows[0]?.d ?? 5;
  const [levels, moves] = await Promise.all([
    pool.query<{ name: string; category: string | null; cost_cents: string; on_hand: string; alert_at: number; kg: boolean }>(
      `SELECT p.name, p.category, p.cost_cents, coalesce(sum(m.quantity), 0) AS on_hand, p.sold_by_weight AS kg,
              coalesce(p.reorder_at, $3) AS alert_at
         FROM products p LEFT JOIN stock_movements m ON m.product_id = p.id AND m.store_id = p.store_id
        WHERE p.store_id = $1 AND p.active AND p.pack_of IS NULL AND ($2 = '' OR p.name ILIKE '%' || $2 || '%')
        GROUP BY p.id ORDER BY on_hand, p.name LIMIT 2000`,
      [o.storeId, q.replace(/[\\%_]/g, (c) => '\\' + c), def],
    ),
    pool.query<{ at: string; name: string; quantity: number; reason: string; note: string | null; staff_name: string | null; kg: boolean }>(
      `SELECT to_char(m.created_at AT TIME ZONE $2, 'DD Mon HH24:MI') AS at, p.name, m.quantity, m.reason, m.note, m.staff_name,
              p.sold_by_weight AS kg
         FROM stock_movements m JOIN products p ON p.id = m.product_id
        WHERE m.store_id = $1 AND m.reason IN ('receive', 'adjust', 'stocktake')
        ORDER BY m.created_at DESC LIMIT 50`,
      [o.storeId, o.tz],
    ),
  ]);
  // Weighed products count grams; their alert level and cost are per kg.
  const state = (r: { on_hand: string; alert_at: number; kg: boolean }) => {
    const n = Number(r.on_hand);
    return n <= 0 ? 'out' : n <= r.alert_at * (r.kg ? 1000 : 1) ? 'low' : 'ok';
  };
  const worth = (r: { on_hand: string; cost_cents: string; kg: boolean }) =>
    Math.round((Math.max(0, Number(r.on_hand)) * Number(r.cost_cents)) / (r.kg ? 1000 : 1));
  const value = levels.rows.reduce((a, r) => a + worth(r), 0);
  const out = levels.rows.filter((r) => state(r) === 'out').length;
  const low = levels.rows.filter((r) => state(r) === 'low').length;
  const shown = show === 'all' ? levels.rows : levels.rows.filter((r) => state(r) === show);
  const rows = shown
    .map((r) => {
      const n = Number(r.on_hand);
      const st = state(r);
      const tag = st === 'out' ? ' <span class="tag refund">Out</span>' : st === 'low' ? ' <span class="tag low">Low</span>' : '';
      return `<tr><td>${esc(r.name)}${r.category ? ` <span class="mute">· ${esc(r.category)}</span>` : ''}${tag}</td>
        <td class="n ${st === 'out' ? 'bad' : st === 'low' ? 'warn' : ''}">${esc(qtyText(n, r.kg))}</td>
        <td class="n">${money(r.cost_cents)}${r.kg ? '/kg' : ''}</td><td class="n">${money(worth(r))}</td></tr>`;
    })
    .join('');
  const moveRows = moves.rows
    .map(
      (m) => `<tr><td>${esc(m.at)}</td><td>${esc(m.name)}</td><td>${esc(REASON[m.reason] ?? m.reason)}${m.note ? ` <span class="mute">· ${esc(m.note)}</span>` : ''}</td>
        <td>${esc(m.staff_name ?? '')}</td><td class="n ${m.quantity < 0 ? 'bad' : ''}">${m.quantity > 0 ? '+' : ''}${esc(qtyText(m.quantity, m.kg))}</td></tr>`,
    )
    .join('');
  const link = (f: StockFilter) => `/owner/stock?show=${f}${q ? `&amp;q=${encodeURIComponent(q)}` : ''}`;
  const tileLink = (f: StockFilter, value: string, label: string, cls = '') =>
    `<a class="tile link${show === f && f !== 'all' ? ' on' : ''}" href="${link(show === f ? 'all' : f)}"><b class="${cls}">${value}</b><span>${esc(label)}</span></a>`;
  const title = show === 'low' ? 'Running low' : show === 'out' ? 'Out of stock' : 'Stock on hand (lowest first)';
  return page(
    `Stock · ${o.storeName}`,
    `<header><h1>${esc(o.storeName)}</h1>${nav('stock')}
      <form method="get" action="/owner/stock"><input type="search" name="q" value="${esc(q)}" placeholder="Search products" aria-label="Search products"> <button class="ghost" type="submit">Search</button></form>
      ${signOut(o)}</header>
    <main>
      <div class="tiles">
        <div class="tile"><b>${money(value)}</b><span>Stock value at cost</span></div>
        ${tileLink('low', String(low), 'Running low', low ? 'warn' : '')}
        ${tileLink('out', String(out), 'Out of stock', out ? 'bad' : '')}
        ${tileLink('all', String(levels.rows.length), q ? 'Products matching' : 'Products')}
      </div>
      <section class="card"><h2>${title}${show !== 'all' ? ` <a class="mute small" href="${link('all')}">Show all</a>` : ''}</h2>
        ${shown.length ? `<div class="scroll"><table><tr><th>Product</th><th class="n">On hand</th><th class="n">Cost</th><th class="n">Value</th></tr>${rows}</table></div>` : `<p class="mute">${levels.rows.length ? 'Nothing here right now.' : 'No products yet. They arrive when a till syncs.'}</p>`}
      </section>
      <section class="card"><h2>Low stock alert</h2>
        <form method="post" action="/owner/settings/low-stock" class="row">
          <label for="low">Show a product as running low at</label>
          <input id="low" name="lowStockDefault" type="number" min="0" max="100000" value="${esc(def)}" required style="width:90px">
          <span>or fewer</span> <button type="submit">Save</button>
          ${saved ? '<span class="ok" role="status">Saved</span>' : ''}
        </form>
        <p class="mute">This is for every product. To give one product its own level, set "Low stock alert at" when editing it on a till.</p>
      </section>
      <section class="card"><h2>Latest deliveries, adjustments and counts</h2>
        ${moves.rows.length ? `<div class="scroll"><table><tr><th>When</th><th>Product</th><th>Type</th><th>By</th><th class="n">Change</th></tr>${moveRows}</table></div>` : '<p class="mute">None yet. Use Stock on a till to receive a delivery or count stock.</p>'}
      </section>
    </main>`,
  );
}

async function dashboard(pool: pg.Pool, o: Owner, date?: string): Promise<string> {
  const day =
    date ??
    (await pool.query<{ d: string }>(`SELECT to_char(now() AT TIME ZONE $1, 'YYYY-MM-DD') AS d`, [o.tz])).rows[0]!.d;
  // [start, end) of that day in the store's time zone.
  const range = `created_at >= ($2::date)::timestamp AT TIME ZONE $3 AND created_at < ($2::date + 1)::timestamp AT TIME ZONE $3`;
  const args = [o.storeId, day, o.tz];

  const [totals, tenders, sales, shifts, devices, settled] = await Promise.all([
    pool.query<Record<string, string | null>>(
      `SELECT count(*) FILTER (WHERE status = 'completed') AS sales,
              coalesce(sum(total_cents) FILTER (WHERE status = 'completed'), 0) AS gross,
              count(*) FILTER (WHERE status = 'refund') AS refunds,
              coalesce(sum(total_cents) FILTER (WHERE status = 'refund'), 0) AS refunded,
              coalesce(sum(gst_cents) FILTER (WHERE status <> 'voided'), 0) AS gst,
              (SELECT coalesce(sum(l.quantity * l.unit_price_cents
                       - CASE WHEN l.gst_free THEN 0 ELSE round(l.quantity * l.unit_price_cents / 11.0) END
                       - l.quantity * l.cost_cents), 0)
                 FROM sale_lines l JOIN sales s2 ON s2.id = l.sale_id
                WHERE s2.store_id = $1 AND s2.status <> 'voided'
                  AND s2.created_at >= ($2::date)::timestamp AT TIME ZONE $3
                  AND s2.created_at < ($2::date + 1)::timestamp AT TIME ZONE $3) AS profit
         FROM sales WHERE store_id = $1 AND ${range}`,
      args,
    ),
    pool.query<{ tender: string; total: string; n: string }>(
      `SELECT p.tender, sum(p.amount_cents) AS total, count(*) AS n
         FROM payments p JOIN sales s ON s.id = p.sale_id
        WHERE s.store_id = $1 AND s.status <> 'voided'
          AND s.created_at >= ($2::date)::timestamp AT TIME ZONE $3
          AND s.created_at < ($2::date + 1)::timestamp AT TIME ZONE $3
        GROUP BY p.tender ORDER BY total DESC`,
      args,
    ),
    pool.query<{ id: string; at: string; status: string; total_cents: string; register_id: string; lines: { name: string; quantity: number; unit_price_cents: number }[]; tenders: string | null }>(
      `SELECT s.id, to_char(s.created_at AT TIME ZONE $3, 'HH24:MI') AS at, s.status, s.total_cents, s.register_id,
              (SELECT coalesce(json_agg(json_build_object('name', l.name, 'quantity', l.quantity, 'unit_price_cents', l.unit_price_cents) ORDER BY l.id), '[]')
                 FROM sale_lines l WHERE l.sale_id = s.id) AS lines,
              (SELECT string_agg(DISTINCT p.tender, ', ') FROM payments p WHERE p.sale_id = s.id) AS tenders
         FROM sales s
        WHERE s.store_id = $1 AND s.created_at >= ($2::date)::timestamp AT TIME ZONE $3
          AND s.created_at < ($2::date + 1)::timestamp AT TIME ZONE $3
        ORDER BY s.created_at DESC LIMIT 300`,
      args,
    ),
    pool.query<{ staff_name: string | null; opened: string; closed: string | null; float_cents: string; expected_cash_cents: string | null; counted_cash_cents: string | null }>(
      `SELECT staff_name, to_char(opened_at AT TIME ZONE $3, 'HH24:MI') AS opened,
              to_char(closed_at AT TIME ZONE $3, 'HH24:MI') AS closed, float_cents, expected_cash_cents, counted_cash_cents
         FROM shifts
        WHERE store_id = $1 AND opened_at >= ($2::date)::timestamp AT TIME ZONE $3
          AND opened_at < ($2::date + 1)::timestamp AT TIME ZONE $3
        ORDER BY opened_at`,
      args,
    ),
    pool.query<{ id: string; name: string; created: string; seen: string | null; revoked_at: string | null }>(
      `SELECT id, name, to_char(created_at AT TIME ZONE $2, 'DD Mon YYYY') AS created,
              to_char(last_seen_at AT TIME ZONE $2, 'DD Mon HH24:MI') AS seen, revoked_at
         FROM devices WHERE store_id = $1 ORDER BY revoked_at NULLS FIRST, created_at`,
      [o.storeId, o.tz],
    ),
    pool.query<{ register_id: string; at: string; staff_name: string | null; expected_cash_cents: string; counted_cash_cents: string; card_system_cents: string; card_terminal_cents: string | null; by_tender: Record<string, number>; note: string | null }>(
      `SELECT register_id, to_char(created_at AT TIME ZONE $3, 'HH24:MI') AS at, staff_name, expected_cash_cents, counted_cash_cents,
              card_system_cents, card_terminal_cents, by_tender, note
         FROM settlements WHERE store_id = $1 AND trading_day = $2::date ORDER BY created_at`,
      args,
    ),
  ]);

  const t = totals.rows[0]!;
  const tile = (label: string, value: string) => `<div class="tile"><b>${value}</b><span>${esc(label)}</span></div>`;
  const tenderLabel: Record<string, string> = { cash: 'Cash', card: 'Card', transfer: 'Bank transfer', ubereats: 'Uber Eats', doordash: 'DoorDash' };

  const saleRows = sales.rows
    .map((s) => {
      const items = s.lines
        .map((l) => `<li>${esc(l.quantity)} × ${esc(l.name)} @ ${money(l.unit_price_cents)}</li>`)
        .join('');
      const tag = s.status === 'completed' ? '' : ` <span class="tag ${esc(s.status)}">${esc(s.status)}</span>`;
      return `<tr><td>${esc(s.at)}</td><td><details><summary>${s.lines.length} item${s.lines.length === 1 ? '' : 's'}${tag}</summary><ul class="items">${items}</ul></details></td>
        <td>${esc((s.tenders ?? '').split(', ').map((x) => tenderLabel[x] ?? x).join(', '))}</td><td class="mute">…${esc(s.register_id.slice(-4))}</td><td class="n">${money(s.total_cents)}</td></tr>`;
    })
    .join('');

  const shiftRows = shifts.rows
    .map((s) => {
      const variance =
        s.counted_cash_cents != null && s.expected_cash_cents != null
          ? Number(s.counted_cash_cents) - Number(s.expected_cash_cents)
          : null;
      return `<tr><td>${esc(s.staff_name ?? '')}</td><td>${esc(s.opened)}–${esc(s.closed ?? 'open')}</td><td class="n">${money(s.float_cents)}</td>
        <td class="n">${s.expected_cash_cents == null ? '' : money(s.expected_cash_cents)}</td><td class="n">${s.counted_cash_cents == null ? '' : money(s.counted_cash_cents)}</td>
        <td class="n ${variance ? 'bad' : ''}">${variance == null ? '' : money(variance)}</td></tr>`;
    })
    .join('');

  const deviceRows = devices.rows
    .map(
      (d) => `<tr><td>${esc(d.name)}</td><td>${esc(d.created)}</td><td>${esc(d.seen ?? 'never')}</td>
        <td>${d.revoked_at ? '<span class="bad">Blocked</span>' : `<form class="inline" method="post" action="/owner/devices/${encodeURIComponent(d.id)}/block"><button class="danger" type="submit">Block</button></form>`}</td></tr>`,
    )
    .join('');

  return page(
    `${o.storeName} · QuickPOS`,
    `<header><h1>${esc(o.storeName)}</h1>${nav('sales')}
      <form method="get" action="/owner"><input type="date" name="date" value="${esc(day)}" aria-label="Day"> <button class="ghost" type="submit">Show</button></form>
      ${signOut(o)}</header>
    <main>
      <div class="tiles">
        ${tile('Sales', money(t.gross))}
        ${tile('Transactions', esc(t.sales ?? '0'))}
        ${tile(`Refunds (${t.refunds ?? 0})`, money(t.refunded))}
        ${tile('GST collected', money(t.gst))}
        ${tile('Gross profit ex GST (est.)', money(t.profit))}
      </div>
      <section class="card"><h2>By payment type</h2>
        ${tenders.rows.length ? `<table><tr><th>Type</th><th class="n">Payments</th><th class="n">Total</th></tr>${tenders.rows.map((r) => `<tr><td>${esc(tenderLabel[r.tender] ?? r.tender)}</td><td class="n">${esc(r.n)}</td><td class="n">${money(r.total)}</td></tr>`).join('')}</table>` : '<p class="mute">No payments on this day.</p>'}
      </section>
      <section class="card"><h2>Sales (${sales.rows.length}${sales.rows.length === 300 ? ', latest 300' : ''})</h2>
        ${sales.rows.length ? `<div class="scroll"><table><tr><th>Time</th><th>Items</th><th>Paid by</th><th>Till</th><th class="n">Total</th></tr>${saleRows}</table></div>` : '<p class="mute">No sales synced for this day yet.</p>'}
      </section>
      <section class="card"><h2>Shifts</h2>
        ${shifts.rows.length ? `<div class="scroll"><table><tr><th>Staff</th><th>Time</th><th class="n">Float</th><th class="n">Expected cash</th><th class="n">Counted</th><th class="n">Over / short</th></tr>${shiftRows}</table></div>` : '<p class="mute">No shifts synced for this day. Shifts arrive when they are closed.</p>'}
      </section>
      <section class="card"><h2>End of day</h2>
        ${settled.rows.length ? `<div class="scroll"><table><tr><th>Till</th><th>Settled</th><th class="n">Cash expected</th><th class="n">Counted</th><th class="n">Over / short</th><th class="n">Card (QuickPOS)</th><th class="n">Card machine</th><th class="n">Delivery apps</th></tr>${settled.rows
          .map((r) => {
            const cash = Number(r.counted_cash_cents) - Number(r.expected_cash_cents);
            const card = r.card_terminal_cents == null ? null : Number(r.card_terminal_cents) - Number(r.card_system_cents);
            const delivery = (r.by_tender.ubereats ?? 0) + (r.by_tender.doordash ?? 0);
            return `<tr><td class="mute">…${esc(r.register_id.slice(-4))}</td><td>${esc(r.at)} ${esc(r.staff_name ?? '')}${r.note ? `<div class="mute small" style="margin:0">${esc(r.note)}</div>` : ''}</td>
              <td class="n">${money(r.expected_cash_cents)}</td><td class="n">${money(r.counted_cash_cents)}</td><td class="n ${cash ? 'bad' : 'ok'}">${money(cash)}</td>
              <td class="n">${money(r.card_system_cents)}</td><td class="n ${card ? 'bad' : ''}">${r.card_terminal_cents == null ? '' : money(r.card_terminal_cents)}</td><td class="n">${money(delivery)}</td></tr>`;
          })
          .join('')}</table></div>` : '<p class="mute">No till has been settled for this day. Use End of day on the till at close.</p>'}
      </section>
      <section class="card" id="tills"><h2>Tills</h2>
        ${devices.rows.length ? `<div class="scroll"><table><tr><th>Name</th><th>Connected</th><th>Last sync</th><th></th></tr>${deviceRows}</table></div>` : '<p class="mute">No tills connected yet.</p>'}
        <p class="mute">Blocking a till stops it syncing straight away. Connect it again from its cloud icon if needed.</p>
      </section>
    </main>`,
  );
}
