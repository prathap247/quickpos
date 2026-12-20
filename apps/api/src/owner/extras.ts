import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { z } from 'zod';
import { TillSettings } from '../routes/tills.js';
import { gstIncluded } from '../core/money.js';
import { guard, shell } from './backoffice.js';
import { billLabel, esc, money, notice, page } from './html.js';

type Form = Record<string, string | undefined>;

const tenderLabel: Record<string, string> = {
  cash: 'Cash', card: 'Card', transfer: 'Bank transfer', ubereats: 'Uber Eats', doordash: 'DoorDash', giftcard: 'Gift card', account: 'Pay later',
};

/** The store's till settings, as saved on the owner site (empty when never set). */
export async function tillSettingsOf(pool: pg.Pool, store: string): Promise<TillSettings> {
  const r = await pool.query<{ till_settings: unknown }>(`SELECT till_settings FROM stores WHERE id = $1`, [store]);
  const p = TillSettings.safeParse(r.rows[0]?.till_settings ?? {});
  return p.success ? p.data : {};
}

/**
 * Owner pages for till settings (pushed to every till), gift cards and the
 * 18+ log, and the customer's receipt page behind the QR code.
 */
export const extraRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    // --- Till settings -------------------------------------------------------

    async function tillsPage(o: Parameters<typeof shell>[0], saved?: string, error?: string) {
      const s = await tillSettingsOf(pool, o.storeId);
      const store = (await pool.query<{ abn: string | null; address: string | null; phone: string | null; at: string | null }>(
        `SELECT abn, address, phone, to_char(till_settings_at AT TIME ZONE $2, 'DD Mon YYYY HH24:MI') AS at FROM stores WHERE id = $1`,
        [o.storeId, o.tz],
      )).rows[0];
      const radio = (name: string, value: string | number, label: string, current: unknown) =>
        `<label class="check"><input type="radio" name="${name}" value="${value}"${String(current) === String(value) ? ' checked' : ''}> ${esc(label)}</label>`;
      return shell(
        o,
        'tills',
        'Till settings',
        `${notice(saved)}${notice(error, true)}
        <form class="card" method="post" action="/owner/tills">
          <h2>Settings for every till <span class="mute small">${store?.at ? `Last changed ${esc(store.at)}` : 'Not set here yet: each till uses its own'}</span></h2>
          <p class="mute">Change these once here; every connected till picks them up within a minute. The printer and card machine stay set on each till.</p>
          <h3>On every receipt</h3>
          <div class="fields">
            <label>Shop name<input name="name" maxlength="100" required value="${esc(s.name ?? o.storeName)}"></label>
            <label>ABN<input name="abn" maxlength="20" value="${esc(s.abn ?? store?.abn ?? '')}"></label>
            <label>Address<input name="address" maxlength="200" value="${esc(s.address ?? store?.address ?? '')}"></label>
            <label>Phone<input name="phone" maxlength="40" value="${esc(s.phone ?? store?.phone ?? '')}"></label>
            <label>Message at the bottom<input name="footer" maxlength="200" value="${esc(s.footer ?? 'Thank you for shopping with us')}"></label>
          </div>
          <h3>Receipts</h3>
          ${radio('printReceipts', 'ask', 'Print only when the customer asks (faster)', s.printReceipts ?? 'ask')}
          ${radio('printReceipts', 'always', 'Print every receipt', s.printReceipts)}
          <h3>Cash drawer opens</h3>
          ${radio('drawerOpenOn', 'complete', 'When a cash sale completes', s.drawerOpenOn ?? 'complete')}
          ${radio('drawerOpenOn', 'pay', 'As soon as Pay is tapped', s.drawerOpenOn)}
          <h3>Lock a till nobody is using</h3>
          ${[0, 2, 5, 10].map((m) => radio('autoLockMinutes', m, m ? `After ${m} minutes` : 'Never', s.autoLockMinutes ?? 5)).join(' ')}
          <h3>EFTPOS cash out</h3>
          ${[[0, 'Off'], [10000, 'Up to $100'], [20000, 'Up to $200'], [50000, 'Up to $500']].map(([v, l]) => radio('cashOutMaxCents', v!, String(l), s.cashOutMaxCents ?? 20000)).join(' ')}
          <h3>Scale labels carry</h3>
          ${radio('scaleLabel', 'price', 'The price', s.scaleLabel ?? 'price')} ${radio('scaleLabel', 'weight', 'The weight', s.scaleLabel)}
          <div class="actions"><button type="submit">Save for every till</button></div>
        </form>`,
      );
    }

    app.get('/owner/tills', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      return tillsPage(o, (req.query as Form).saved ? 'Saved. Tills pick it up at their next sync.' : undefined);
    });

    app.post('/owner/tills', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const blank = (v: string | undefined) => (v ?? '').trim() || null;
      const parsed = TillSettings.safeParse({
        name: (f.name ?? '').trim(),
        abn: (f.abn ?? '').trim(),
        address: blank(f.address),
        phone: blank(f.phone),
        footer: (f.footer ?? '').trim(),
        printReceipts: f.printReceipts,
        drawerOpenOn: f.drawerOpenOn,
        autoLockMinutes: f.autoLockMinutes === undefined ? undefined : Number(f.autoLockMinutes),
        cashOutMaxCents: f.cashOutMaxCents === undefined ? undefined : Number(f.cashOutMaxCents),
        scaleLabel: f.scaleLabel,
      });
      if (!parsed.success) return tillsPage(o, undefined, 'Check the shop name and choices, then save again.');
      const abn = (parsed.data.abn ?? '').replace(/\s/g, '');
      if (abn && !/^\d{11}$/.test(abn)) return tillsPage(o, undefined, 'An ABN is 11 digits.');
      await pool.query(
        `UPDATE stores SET till_settings = $2, till_settings_at = clock_timestamp(), abn = $3, address = $4, phone = $5 WHERE id = $1`,
        [o.storeId, JSON.stringify(parsed.data), parsed.data.abn || null, parsed.data.address ?? null, parsed.data.phone ?? null],
      );
      req.log.info({ storeId: o.storeId, by: o.userId }, 'till settings changed');
      return reply.redirect('/owner/tills?saved=1', 303);
    });

    // --- Gift cards and the 18+ log ------------------------------------------

    app.get('/owner/cards', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const q = z.string().trim().toUpperCase().max(40).catch('').parse((req.query as Form).q);
      const [cards, refusals, checks, owing, opens] = await Promise.all([
        pool.query<{ code: string; balance: string; loaded: string; spent: string; created: string; last: string | null }>(
          `SELECT g.code, coalesce(sum(m.amount_cents), 0) AS balance,
                  coalesce(sum(m.amount_cents) FILTER (WHERE m.amount_cents > 0), 0) AS loaded,
                  coalesce(-sum(m.amount_cents) FILTER (WHERE m.amount_cents < 0), 0) AS spent,
                  to_char(g.created_at AT TIME ZONE $2, 'DD Mon YYYY') AS created,
                  to_char(max(m.created_at) AT TIME ZONE $2, 'DD Mon YYYY') AS last
             FROM gift_cards g LEFT JOIN gift_card_moves m ON m.store_id = g.store_id AND m.code = g.code
            WHERE g.store_id = $1 AND ($3 = '' OR g.code LIKE '%' || $3 || '%')
            GROUP BY g.code, g.created_at ORDER BY g.created_at DESC LIMIT 200`,
          [o.storeId, o.tz, q.replace(/[^A-Z0-9]/g, '')],
        ),
        pool.query<{ at: string; item: string; staff_name: string | null; register_id: string }>(
          `SELECT to_char(created_at AT TIME ZONE $2, 'DD Mon YYYY HH24:MI') AS at, item, staff_name, register_id
             FROM age_refusals WHERE store_id = $1 ORDER BY created_at DESC LIMIT 200`,
          [o.storeId, o.tz],
        ),
        pool.query<{ age_check: string | null; n: string }>(
          `SELECT age_check, count(*) AS n FROM sales
            WHERE store_id = $1 AND age_verified AND created_at > now() - interval '30 days' GROUP BY age_check`,
          [o.storeId],
        ),
        pool.query<{ name: string; phone: string | null; owed: string; last: string }>(
          `SELECT m.name, m.phone, sum(p.amount_cents) AS owed,
                  to_char(max(s.created_at) AT TIME ZONE $2, 'DD Mon YYYY') AS last
             FROM payments p JOIN sales s ON s.id = p.sale_id JOIN members m ON m.id = s.member_id
            WHERE s.store_id = $1 AND p.tender = 'account'
            GROUP BY m.id, m.name, m.phone HAVING sum(p.amount_cents) <> 0 ORDER BY sum(p.amount_cents) DESC LIMIT 200`,
          [o.storeId, o.tz],
        ),
        pool.query<{ at: string; reason: string; staff_name: string | null; register_id: string }>(
          `SELECT to_char(created_at AT TIME ZONE $2, 'DD Mon YYYY HH24:MI') AS at, reason, staff_name, register_id
             FROM drawer_opens WHERE store_id = $1 ORDER BY created_at DESC LIMIT 200`,
          [o.storeId, o.tz],
        ),
      ]);
      const owedTotal = owing.rows.reduce((a, r) => a + Number(r.owed), 0);
      const outstanding = cards.rows.reduce((a, c) => a + Number(c.balance), 0);
      const checkCount = (k: string | null) => Number(checks.rows.find((r) => r.age_check === k)?.n ?? 0);
      return shell(
        o,
        'cards',
        'Gift cards, pay later and ID checks',
        `<div class="tiles">
          <div class="tile"><b>${money(outstanding)}</b><span>Owed on gift cards and credit${cards.rows.length === 200 ? ' (latest 200)' : ''}</span></div>
          <div class="tile"><b>${checkCount('id')}</b><span>ID checked, 30 days</span></div>
          <div class="tile"><b>${checkCount('over25')}</b><span>Clearly over 25, 30 days</span></div>
          <div class="tile"><b>${refusals.rows.length}</b><span>Refused 18+ sales</span></div>
          <div class="tile"><b>${money(owedTotal)}</b><span>Owed to you on pay later</span></div>
        </div>
        <section class="card"><h2>Pay later</h2>
          ${owing.rows.length ? `<div class="scroll"><table><tr><th>Customer</th><th>Phone</th><th>Last bill</th><th class="n">Owes</th></tr>
            ${owing.rows.map((r) => `<tr><td><b>${esc(r.name)}</b></td><td>${esc(r.phone ?? '')}</td><td>${esc(r.last)}</td><td class="n"><b>${money(r.owed)}</b></td></tr>`).join('')}
          </table></div>` : '<p class="mute">Nobody owes anything.</p>'}
          <p class="mute">Regular customers can pay later at the till (add the member, then Pay later). They pay it off at any till: ⋮, Pay later account.</p>
        </section>
        <section class="card"><h2>Gift cards and store credit
          <form method="get" action="/owner/cards" class="inline"><input type="search" name="q" value="${esc(q)}" placeholder="Card code" aria-label="Card code"> <button class="ghost" type="submit">Find</button></form></h2>
          ${cards.rows.length ? `<div class="scroll"><table><tr><th>Code</th><th>Issued</th><th>Last used</th><th class="n">Put on</th><th class="n">Spent</th><th class="n">Balance</th></tr>
            ${cards.rows.map((c) => `<tr><td><b>${esc(c.code)}</b></td><td>${esc(c.created)}</td><td>${esc(c.last ?? '')}</td><td class="n">${money(c.loaded)}</td><td class="n">${money(c.spent)}</td><td class="n"><b>${money(c.balance)}</b></td></tr>`).join('')}
          </table></div>` : '<p class="mute">No gift cards yet. Sell one from a till (⋮, Sell gift card), or refund to store credit.</p>'}
          <p class="mute">Money on gift cards is owed to customers until spent. Store credit comes from refunds.</p>
        </section>
        <section class="card"><h2>Refused 18+ sales</h2>
          ${refusals.rows.length ? `<div class="scroll"><table><tr><th>When</th><th>Item</th><th>Staff</th><th>Till</th></tr>
            ${refusals.rows.map((r) => `<tr><td>${esc(r.at)}</td><td>${esc(r.item)}</td><td>${esc(r.staff_name ?? '')}</td><td class="mute">…${esc(r.register_id.slice(-4))}</td></tr>`).join('')}
          </table></div>` : '<p class="mute">No refusals recorded.</p>'}
          <p class="mute">Every 18+ sale records whether ID was checked or the customer was clearly over 25, and every refusal is listed here for your liquor licence records.</p>
        </section>
        <section class="card"><h2>Drawer opened with no sale</h2>
          ${opens.rows.length ? `<div class="scroll"><table><tr><th>When</th><th>Why</th><th>Staff</th><th>Till</th></tr>
            ${opens.rows.map((r) => `<tr><td>${esc(r.at)}</td><td>${esc(r.reason)}</td><td>${esc(r.staff_name ?? '')}</td><td class="mute">…${esc(r.register_id.slice(-4))}</td></tr>`).join('')}
          </table></div>` : '<p class="mute">The drawer has not been opened without a sale.</p>'}
        </section>`,
      );
    });

    // --- Receipt behind the QR code ------------------------------------------

    app.get('/r/:token', async (req, reply) => {
      reply.type('text/html; charset=utf-8');
      const m = /^([A-Za-z0-9-]{1,64})\.([a-z0-9]{12,32})$/.exec((req.params as { token: string }).token);
      const missing = () =>
        reply.code(404).send(page('Receipt', `<main><section class="card"><h2>Receipt not found</h2>
          <p>This receipt is not here yet. Receipts arrive a few seconds after paying; refresh in a moment.</p></section></main>`, 15));
      if (!m) return missing();
      const s = (await pool.query<{
        id: string; store_id: string; bill_number: number | null; lane: number | null; status: string; total_cents: string; gst_cents: string;
        rounding_cents: string; at: string; store_name: string; abn: string | null; address: string | null; phone: string | null;
        timezone: string; note: string | null; discount_cents: string;
      }>(
        `SELECT s.id, s.store_id, s.bill_number, s.lane, s.status, s.total_cents, s.gst_cents, s.rounding_cents, s.note, s.discount_cents,
                to_char(s.created_at AT TIME ZONE st.timezone, 'DD Mon YYYY HH24:MI') AS at,
                st.name AS store_name, st.abn, st.address, st.phone, st.timezone
           FROM sales s JOIN stores st ON st.id = s.store_id
          WHERE s.id = $1 AND s.receipt_key = $2`,
        [m[1], m[2]],
      )).rows[0];
      if (!s) return missing();
      const ts = await tillSettingsOf(pool, s.store_id);
      const [lines, pays] = await Promise.all([
        pool.query<{ name: string; quantity: number; unit_price_cents: string; gst_free: boolean; weight_grams: number | null }>(
          `SELECT name, quantity, unit_price_cents, gst_free, weight_grams FROM sale_lines WHERE sale_id = $1 ORDER BY id`, [s.id]),
        pool.query<{ tender: string; amount_cents: string; card_label: string | null; cash_out: boolean }>(
          `SELECT tender, amount_cents, card_label, cash_out FROM payments WHERE sale_id = $1 ORDER BY id`, [s.id]),
      ]);
      const name = ts.name ?? s.store_name;
      const abn = ts.abn ?? s.abn;
      const taxable = lines.rows.filter((l) => !l.gst_free).reduce((a, l) => a + Number(l.unit_price_cents) * l.quantity, 0);
      const row = (a: string, b: string, cls = '') => `<tr class="${cls}"><td>${a}</td><td class="n">${b}</td></tr>`;
      return page(
        `Receipt ${billLabel(s.lane, s.bill_number)} · ${name}`,
        `<main style="max-width:520px;margin:0 auto"><section class="card">
          <h2>${esc(name)}</h2>
          <p class="mute" style="margin-top:-8px">${esc([ts.address ?? s.address, ts.phone ?? s.phone].filter(Boolean).join(' · '))}${abn ? `<br>ABN ${esc(abn)}` : ''}</p>
          <p><b>${s.status === 'refund' ? 'Refund / adjustment note' : 'Tax invoice'}</b> · Bill ${esc(billLabel(s.lane, s.bill_number))} · ${esc(s.at)}</p>
          <table>
            ${lines.rows.map((l) => row(`${l.quantity !== 1 ? `${esc(l.quantity)} × ` : ''}${esc(l.name)}${l.weight_grams ? ` <span class="mute">${esc((l.weight_grams / 1000).toFixed(3))} kg</span>` : ''}${l.gst_free ? ' <span class="mute">*</span>' : ''}`, money(Number(l.unit_price_cents) * l.quantity))).join('')}
            ${Number(s.discount_cents) ? row('Bill discount (included above)', money(-Number(s.discount_cents))) : ''}
            ${row('<b>Total</b>', `<b>${money(s.total_cents)}</b>`)}
            ${Number(s.rounding_cents) ? row('Cash rounding', money(s.rounding_cents)) : ''}
            ${pays.rows.map((p) => row(p.cash_out ? 'Cash out' : esc(p.tender === 'card' && p.card_label ? p.card_label : (tenderLabel[p.tender] ?? p.tender)), money(p.cash_out ? -Number(p.amount_cents) : p.amount_cents))).join('')}
            ${row('GST included', money(gstIncluded(taxable)))}
          </table>
          ${lines.rows.some((l) => l.gst_free) ? '<p class="mute small">* GST-free</p>' : ''}
          ${s.note ? `<p>Note: ${esc(s.note)}</p>` : ''}
          <p class="mute">${esc(ts.footer ?? 'Thank you for shopping with us')}</p>
        </section></main>`,
      );
    });
  };
