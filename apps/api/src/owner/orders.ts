import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { esc, fidField, formId, money, notice, parseMoney, plain } from './html.js';
import { guard, shell } from './backoffice.js';
import { isEmail, type Mailer } from '../alerts/email.js';
import { inTransaction } from '../db/pool.js';
import { parseExpiry } from './expiry.js';
import { orderDaysText, WEEKDAYS } from '../alerts/auto-orders.js';
import type { Owner } from './routes.js';

type Form = Record<string, string | undefined>;
const STATUS: Record<string, string> = { draft: 'Draft', ordered: 'Ordered', received: 'Received', cancelled: 'Cancelled' };

/**
 * Suppliers and purchase orders. An order starts as a draft (by hand, or
 * suggested from what is running low), is marked ordered, and is received:
 * receiving adds the stock and updates each product's cost.
 */
/**
 * Receives an ordered purchase order once, inside the caller's transaction:
 * a stock move per line with [received] units (by line id; a line left out
 * counts as ordered) and the new cost on each product. False when the order
 * is not in this store or not waiting to be received.
 */
export async function receiveOrder(
  client: pg.PoolClient,
  storeId: string,
  orderId: string,
  received: (line: { id: string; product_id: string; quantity: number; unit_cost_cents: number }) => { qty: number; cost: number; expiresOn?: string | null },
  staffName: string,
): Promise<boolean> {
  const h = await client.query<{ number: number }>(
    `SELECT number FROM purchase_orders WHERE id = $1 AND store_id = $2 AND status = 'ordered' FOR UPDATE`,
    [orderId, storeId],
  );
  if (!h.rows[0]) return false;
  const lines = (await client.query<{ id: string; product_id: string; quantity: number; unit_cost_cents: string }>(
    `SELECT id, product_id, quantity, unit_cost_cents FROM purchase_order_lines WHERE order_id = $1`, [orderId],
  )).rows;
  for (const l of lines) {
    const { qty: q, cost: c, expiresOn } = received({ ...l, unit_cost_cents: Number(l.unit_cost_cents) });
    await client.query(`UPDATE purchase_order_lines SET received_qty = $2, unit_cost_cents = $3 WHERE id = $1`, [l.id, q, c]);
    if (q > 0) {
      await client.query(
        `INSERT INTO stock_movements (store_id, product_id, quantity, reason, ref_id, client_id, note, staff_name, unit_cost_cents, expires_on)
         VALUES ($1, $2, $3, 'receive', $4, $5, $6, $7, $8, $9)`,
        [storeId, l.product_id, q, orderId, `po-${orderId}-${l.id}`, `PO ${h.rows[0].number}`, staffName, c, expiresOn ?? null],
      );
      await client.query(`UPDATE products SET cost_cents = $3, updated_at = clock_timestamp() WHERE id = $1 AND store_id = $2 AND cost_cents <> $3`, [
        l.product_id, storeId, c,
      ]);
    }
  }
  await client.query(`UPDATE purchase_orders SET status = 'received', received_at = now() WHERE id = $1`, [orderId]);
  return true;
}

/** The order as an email to the supplier: a table and plain text. */
export function orderEmail(storeName: string, h: { number: number; supplier: string; note: string | null },
  lines: { name: string; barcode: string | null; quantity: number }[], replyHint?: string) {
  const subject = `Order ${h.number} from ${storeName}`;
  const rows = lines.map((l) => `<tr><td style="padding:6px 10px;border-bottom:1px solid #ddd">${esc(l.name)}</td>`
    + `<td style="padding:6px 10px;border-bottom:1px solid #ddd">${esc(l.barcode ?? '')}</td>`
    + `<td style="padding:6px 10px;border-bottom:1px solid #ddd;text-align:right"><b>${esc(l.quantity)}</b></td></tr>`).join('');
  const html = `<p>Hello ${esc(h.supplier)},</p><p>Please supply the following for <b>${esc(storeName)}</b> (order ${esc(h.number)}):</p>
    <table style="border-collapse:collapse;font-family:Arial,sans-serif;font-size:14px"><tr><th style="text-align:left;padding:6px 10px">Product</th>
    <th style="text-align:left;padding:6px 10px">Barcode</th><th style="text-align:right;padding:6px 10px">Quantity</th></tr>${rows}</table>
    ${h.note ? `<p>${esc(h.note)}</p>` : ''}<p>Thank you.${replyHint ? ` ${esc(replyHint)}` : ''}</p>`;
  const text = [`Hello ${h.supplier},`, '', `Please supply the following for ${storeName} (order ${h.number}):`, '',
    ...lines.map((l) => `${l.quantity} x ${l.name}${l.barcode ? ` (${l.barcode})` : ''}`), '', ...(h.note ? [h.note, ''] : []),
    `Thank you.${replyHint ? ` ${replyHint}` : ''}`].join('\n');
  return { subject, html, text };
}

export const orderRoutes =
  (pool: pg.Pool, mail: { mailer?: Mailer } = {}): FastifyPluginAsync =>
  async (app) => {
    async function listPage(o: Owner, saved?: string, error?: string) {
      const [suppliers, orders] = await Promise.all([
        pool.query<{ id: string; name: string; contact: string | null; phone: string | null; email: string | null; products: string; order_days: number[] }>(
          `SELECT s.*, (SELECT count(*) FROM products p WHERE p.supplier_id = s.id AND p.active) AS products
             FROM suppliers s WHERE s.store_id = $1 ORDER BY s.name`,
          [o.storeId],
        ),
        pool.query<{ id: string; number: number; status: string; supplier: string; created: string; lines: string; total: string | null }>(
          `SELECT o.id, o.number, o.status, s.name AS supplier, to_char(o.created_at AT TIME ZONE $2, 'DD Mon YYYY') AS created,
                  (SELECT count(*) FROM purchase_order_lines l WHERE l.order_id = o.id) AS lines,
                  (SELECT sum(l.quantity * l.unit_cost_cents) FROM purchase_order_lines l WHERE l.order_id = o.id) AS total
             FROM purchase_orders o JOIN suppliers s ON s.id = o.supplier_id
            WHERE o.store_id = $1 ORDER BY o.number DESC LIMIT 200`,
          [o.storeId, o.tz],
        ),
      ]);
      const supplierOptions = suppliers.rows.map((s) => `<option value="${esc(s.id)}">${esc(s.name)}</option>`).join('');
      return shell(
        o,
        'orders',
        'Orders',
        `${notice(saved)}${notice(error, true)}
        <section class="card"><h2>Purchase orders</h2>
          ${suppliers.rows.length ? `<form class="row" method="post" action="/owner/orders" style="margin-bottom:12px">${fidField()}
            <select name="supplierId" aria-label="Supplier">${supplierOptions}</select>
            <label class="check"><input type="checkbox" name="suggest" value="1" checked> Fill with products running low</label>
            <button type="submit">New order</button></form>` : '<p class="mute">Add a supplier first.</p>'}
          ${orders.rows.length ? `<div class="scroll"><table><tr><th>No.</th><th>Supplier</th><th>Created</th><th>Status</th><th class="n">Lines</th><th class="n">Cost ex GST</th></tr>
            ${orders.rows.map((r) => `<tr><td><a href="/owner/orders/${encodeURIComponent(r.id)}">PO ${esc(r.number)}</a></td><td>${esc(r.supplier)}</td><td>${esc(r.created)}</td><td>${esc(STATUS[r.status])}</td><td class="n">${esc(r.lines)}</td><td class="n">${money(r.total)}</td></tr>`).join('')}</table></div>` : '<p class="mute">No orders yet.</p>'}
        </section>
        <section class="card"><h2>Suppliers</h2>
          ${suppliers.rows.length ? `<div class="scroll"><table><tr><th>Name</th><th>Contact</th><th>Order days</th><th class="n">Products</th><th></th></tr>
            ${suppliers.rows.map((s) => `<tr><td>${esc(s.name)}</td><td>${esc([s.contact, s.phone, s.email].filter(Boolean).join(' · '))}</td>
              <td>${s.order_days.length ? esc(orderDaysText(s.order_days)) : '<span class="mute">Not set</span>'}</td><td class="n">${esc(s.products)}</td>
              <td><a href="/owner/suppliers/${encodeURIComponent(s.id)}">Change</a></td></tr>`).join('')}</table></div>
            <p class="mute small">With order days set, QuickPOS drafts that supplier's order early on each order day from what will run out before the next delivery. You check it and tap Send.</p>` : ''}
          <form method="post" action="/owner/suppliers" style="margin-top:12px">${fidField()}<div class="fields">
            <label>Supplier name<input name="name" required maxlength="100"></label>
            <label>Contact person<input name="contact" maxlength="100"></label>
            <label>Phone<input name="phone" type="tel" maxlength="30"></label>
            <label>Email<input name="email" type="email" maxlength="200"></label>
          </div><div class="actions"><button type="submit">Add supplier</button></div></form>
          <p class="mute">Set each product's supplier on the Products page; suggested orders use it.</p>
        </section>`,
      );
    }

    app.get('/owner/orders', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      return listPage(o, (req.query as Form).saved);
    });

    app.post('/owner/suppliers', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const name = (f.name ?? '').trim().slice(0, 100);
      if (!name) return listPage(o, undefined, 'Enter the supplier name.');
      const id = formId(f);
      const same = await pool.query(`SELECT 1 FROM suppliers WHERE store_id = $1 AND lower(trim(name)) = lower($2) AND id <> $3`, [o.storeId, name, id]);
      if (same.rowCount) return listPage(o, undefined, `There is already a supplier called ${name}.`);
      const t = (v?: string) => (v ?? '').trim().slice(0, 200) || null;
      await pool.query(`INSERT INTO suppliers (id, store_id, name, contact, phone, email) VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT (id) DO NOTHING`, [
        id, o.storeId, name, t(f.contact), t(f.phone), t(f.email),
      ]);
      return reply.redirect(`/owner/orders?saved=${encodeURIComponent(`Added ${name}`)}`, 303);
    });

    /** New draft order. With suggest, adds this supplier's products (or any without a supplier) at or below their alert level. */
    app.post('/owner/orders', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const s = await pool.query(`SELECT 1 FROM suppliers WHERE id = $1 AND store_id = $2`, [f.supplierId, o.storeId]);
      if (!s.rowCount) return listPage(o, undefined, 'Choose a supplier.');
      const id = formId(f);
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        // Lock the store row so two new orders never take the same number.
        await client.query(`SELECT 1 FROM stores WHERE id = $1 FOR UPDATE`, [o.storeId]);
        const made = await client.query(
          `INSERT INTO purchase_orders (id, store_id, supplier_id, number, status)
           VALUES ($1, $2, $3, (SELECT coalesce(max(number), 0) + 1 FROM purchase_orders WHERE store_id = $2), 'draft')
           ON CONFLICT (id) DO NOTHING`,
          [id, o.storeId, f.supplierId],
        );
        // The same form sent twice: the order already exists, open it.
        if (!made.rowCount) {
          await client.query('ROLLBACK');
          return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
        }
        if (f.suggest === '1') {
          // Order enough to get back to twice the alert level (at least 1).
          await client.query(
            `INSERT INTO purchase_order_lines (order_id, product_id, quantity, unit_cost_cents)
             SELECT $1, p.id, greatest(1, 2 * coalesce(p.reorder_at, st.low_stock_default) - coalesce(sum(m.quantity), 0)), p.cost_cents
               FROM products p JOIN stores st ON st.id = p.store_id
               LEFT JOIN stock_movements m ON m.product_id = p.id AND m.store_id = p.store_id
              WHERE p.store_id = $2 AND p.active AND (p.supplier_id = $3 OR p.supplier_id IS NULL)
              GROUP BY p.id, st.low_stock_default
             HAVING coalesce(sum(m.quantity), 0) <= coalesce(p.reorder_at, st.low_stock_default)
              ORDER BY p.name LIMIT 300`,
            [id, o.storeId, f.supplierId],
          );
        }
        await client.query('COMMIT');
      } catch (e) {
        await client.query('ROLLBACK').catch(() => {});
        throw e;
      } finally {
        client.release();
      }
      return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
    });

    async function orderPage(o: Owner, id: string, saved?: string, error?: string) {
      const h = (
        await pool.query<{ id: string; number: number; status: string; supplier: string; contact: string | null; phone: string | null; email: string | null; created: string; ordered: string | null; received: string | null; note: string | null; emailed: string | null; emailed_to: string | null; auto: boolean }>(
          `SELECT o.*, s.name AS supplier, s.contact, s.phone, s.email,
                  to_char(o.created_at AT TIME ZONE $3, 'DD Mon YYYY') AS created,
                  to_char(o.ordered_at AT TIME ZONE $3, 'DD Mon YYYY') AS ordered,
                  to_char(o.received_at AT TIME ZONE $3, 'DD Mon YYYY HH24:MI') AS received,
                  to_char(o.emailed_at AT TIME ZONE $3, 'DD Mon HH24:MI') AS emailed
             FROM purchase_orders o JOIN suppliers s ON s.id = o.supplier_id WHERE o.id = $1 AND o.store_id = $2`,
          [id, o.storeId, o.tz],
        )
      ).rows[0];
      if (!h) return undefined;
      const lines = (
        await pool.query<{ id: string; name: string; barcode: string | null; quantity: number; unit_cost_cents: string; received_qty: number | null; on_hand: string }>(
          `SELECT l.id, p.name, (SELECT min(code) FROM barcodes b WHERE b.product_id = p.id) AS barcode, l.quantity, l.unit_cost_cents, l.received_qty,
                  (SELECT coalesce(sum(quantity), 0) FROM stock_movements m WHERE m.product_id = p.id AND m.store_id = $2) AS on_hand
             FROM purchase_order_lines l JOIN products p ON p.id = l.product_id WHERE l.order_id = $1 ORDER BY p.name`,
          [id, o.storeId],
        )
      ).rows;
      const products = (await pool.query<{ name: string }>(`SELECT name FROM products WHERE store_id = $1 AND active ORDER BY name LIMIT 3000`, [o.storeId])).rows;
      const total = lines.reduce((a, l) => a + l.quantity * Number(l.unit_cost_cents), 0);
      const draft = h.status === 'draft';
      const receiving = h.status === 'ordered';
      const act = (path: string, label: string, cls = '') =>
        `<form class="inline" method="post" action="/owner/orders/${encodeURIComponent(id)}/${path}"><button class="${cls}" type="submit">${label}</button></form>`;
      const lineRows = lines
        .map(
          (l) => `<tr><td>${esc(l.name)}<div class="mute small" style="margin:0">${esc(l.barcode ?? '')} · on hand ${esc(l.on_hand)}</div></td>
          <td class="n">${draft ? `<input form="draft" name="q_${esc(l.id)}" type="number" min="0" max="100000" value="${esc(l.quantity)}" style="width:80px" aria-label="Quantity">` : esc(l.quantity)}</td><td class="n">${money(l.unit_cost_cents)}</td><td class="n">${money(l.quantity * Number(l.unit_cost_cents))}</td>
          <td class="n">${receiving ? `<input form="receive" name="q_${esc(l.id)}" type="number" min="0" max="100000" value="${esc(l.quantity)}" style="width:80px" aria-label="Received">
              <input form="receive" name="c_${esc(l.id)}" inputmode="decimal" value="${esc(plain(l.unit_cost_cents))}" style="width:90px" aria-label="Cost">
              <input form="receive" name="e_${esc(l.id)}" type="date" style="width:150px" aria-label="Best before" title="Best before (optional)">` : esc(l.received_qty ?? '')}</td>
          <td>${draft ? act(`lines/${encodeURIComponent(l.id)}/remove`, 'Remove', 'danger') : ''}</td></tr>`,
        )
        .join('');
      return shell(
        o,
        'orders',
        `PO ${h.number}`,
        `${notice(saved)}${notice(error, true)}
        <section class="card"><h2>Purchase order ${esc(h.number)} · ${esc(STATUS[h.status])} <a class="small" href="/owner/orders">All orders</a></h2>
          <p><b>${esc(h.supplier)}</b> <span class="mute">${esc([h.contact, h.phone, h.email].filter(Boolean).join(' · '))}</span><br>
          <span class="mute">Created ${esc(h.created)}${h.ordered ? ` · ordered ${esc(h.ordered)}` : ''}${h.emailed ? ` · emailed to ${esc(h.emailed_to)} ${esc(h.emailed)}` : ''}${h.received ? ` · received ${esc(h.received)}` : ''}</span></p>
          ${receiving ? '<p class="mute">When the delivery arrives, receive it here or on a till: Stock, Receive order, then scan each item.</p>' : ''}
          ${draft && h.auto ? '<p class="notice" style="margin-top:0">QuickPOS drafted this on the order day from what will run out before the next delivery. Change any quantity (0 removes it), then send.</p>' : ''}
          ${draft && !h.email ? '<p class="mute">Add the supplier\'s email to send orders straight from here.</p>' : ''}
          ${lines.length ? `<div class="scroll"><table><tr><th>Product</th><th class="n">Qty</th><th class="n">Cost ex GST</th><th class="n">Line</th><th class="n">${receiving ? 'Received qty, cost and best before' : 'Received'}</th><th></th></tr>${lineRows}
            <tr><td><b>Total</b></td><td></td><td></td><td class="n"><b>${money(total)}</b></td><td></td><td></td></tr></table></div>` : '<p class="mute">No products on this order yet.</p>'}
          <div class="actions">
            ${draft && lines.length ? `<form id="draft" class="inline" method="post" action="/owner/orders/${encodeURIComponent(id)}/quantities">
              ${h.email ? `<button type="submit" formaction="/owner/orders/${encodeURIComponent(id)}/email">Send to ${esc(h.email)}</button>` : ''}
              <button type="submit" formaction="/owner/orders/${encodeURIComponent(id)}/ordered"${h.email ? ' class="ghost"' : ''}>${h.email ? 'Mark as ordered (no email)' : 'Mark as ordered'}</button>
              <button class="ghost" type="submit">Save quantities</button></form>` : ''}
            ${receiving && h.email ? act('email', 'Email it again', 'ghost') : ''}
            ${receiving ? `<form id="receive" class="inline" method="post" action="/owner/orders/${encodeURIComponent(id)}/receive"><button type="submit">Receive into stock</button></form>` : ''}
            ${draft || receiving ? act('cancel', 'Cancel order', 'danger') : ''}
          </div>
          ${receiving ? '<p class="mute">Change a quantity if the delivery was short. Receiving adds the stock and updates each product\'s cost.</p>' : ''}
        </section>
        ${draft ? `<form class="card" method="post" action="/owner/orders/${encodeURIComponent(id)}/lines"><h2>Add a product</h2>
          <datalist id="products">${products.map((p) => `<option value="${esc(p.name)}">`).join('')}</datalist>
          <div class="fields"><label>Product (name or barcode)<input name="product" list="products" required></label>
            <label>Quantity<input name="quantity" type="number" min="1" max="100000" value="1" required></label>
            <label>Cost ex GST (blank: current cost)<input name="cost" inputmode="decimal"></label></div>
          <div class="actions"><button type="submit">Add</button></div></form>` : ''}`,
      );
    }

    app.get('/owner/orders/:id', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const html = await orderPage(o, (req.params as { id: string }).id, (req.query as Form).saved);
      return html ?? reply.redirect('/owner/orders', 303);
    });

    /** Loads the order if it belongs to the owner's store and is in [status]. */
    async function orderIn(o: Owner, id: string, status: string[]) {
      const r = await pool.query<{ status: string }>(`SELECT status FROM purchase_orders WHERE id = $1 AND store_id = $2`, [id, o.storeId]);
      return r.rows[0] && status.includes(r.rows[0].status);
    }

    app.post('/owner/orders/:id/lines', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      if (!(await orderIn(o, id, ['draft']))) return reply.redirect('/owner/orders', 303);
      const f = (req.body ?? {}) as Form;
      const name = (f.product ?? '').trim();
      const p = await pool.query<{ id: string; cost_cents: string }>(
        `SELECT id, cost_cents FROM products WHERE store_id = $1 AND active
            AND (lower(name) = lower($2) OR id IN (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $2)) LIMIT 2`,
        [o.storeId, name],
      );
      const qty = z.coerce.number().int().min(1).max(100_000).safeParse(f.quantity);
      const cost = f.cost?.trim() ? parseMoney(f.cost) : Number(p.rows[0]?.cost_cents ?? 0);
      if (p.rows.length !== 1) return orderPage(o, id, undefined, p.rows.length ? 'More than one product has that name. Use its barcode.' : 'No product with that name or barcode.');
      if (!qty.success || cost === undefined) return orderPage(o, id, undefined, 'Enter a whole quantity and a cost like 2.40.');
      await pool.query(
        `INSERT INTO purchase_order_lines (order_id, product_id, quantity, unit_cost_cents) VALUES ($1,$2,$3,$4)
         ON CONFLICT (order_id, product_id) DO UPDATE SET quantity = purchase_order_lines.quantity + EXCLUDED.quantity, unit_cost_cents = EXCLUDED.unit_cost_cents`,
        [id, p.rows[0]!.id, qty.data, cost],
      );
      return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
    });

    app.post('/owner/orders/:id/lines/:line/remove', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id, line } = req.params as { id: string; line: string };
      if (await orderIn(o, id, ['draft'])) await pool.query(`DELETE FROM purchase_order_lines WHERE id = $1 AND order_id = $2`, [Number(line) || 0, id]);
      return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
    });

    /** Quantities typed on a draft (q_<line id>); 0 removes the line. */
    async function applyQuantities(o: Owner, id: string, f: Form) {
      if (!(await orderIn(o, id, ['draft']))) return;
      for (const [k, v] of Object.entries(f)) {
        const m = /^q_(\d{1,18})$/.exec(k);
        if (!m) continue;
        const q = z.coerce.number().int().min(0).max(100_000).safeParse(v);
        if (!q.success) continue;
        if (q.data === 0) await pool.query(`DELETE FROM purchase_order_lines WHERE id = $1 AND order_id = $2`, [m[1], id]);
        else await pool.query(`UPDATE purchase_order_lines SET quantity = $3 WHERE id = $1 AND order_id = $2`, [m[1], id, q.data]);
      }
    }

    app.post('/owner/orders/:id/quantities', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      await applyQuantities(o, id, (req.body ?? {}) as Form);
      return reply.redirect(`/owner/orders/${encodeURIComponent(id)}?saved=${encodeURIComponent('Quantities saved.')}`, 303);
    });

    async function supplierPage(o: Owner, id: string, error?: string) {
      const s = (await pool.query<{ id: string; name: string; contact: string | null; phone: string | null; email: string | null; order_days: number[] }>(
        `SELECT id, name, contact, phone, email, order_days FROM suppliers WHERE id = $1 AND store_id = $2`, [id, o.storeId])).rows[0];
      if (!s) return undefined;
      const days = WEEKDAYS.map((d, i) => `<label class="check"><input type="checkbox" name="day${i + 1}" value="1"${s.order_days.includes(i + 1) ? ' checked' : ''}> ${d}</label>`).join(' ');
      return shell(o, 'orders', s.name, `${notice(error, true)}
        <form class="card" method="post" action="/owner/suppliers/${encodeURIComponent(s.id)}"><h2>${esc(s.name)} <a class="small" href="/owner/orders">Orders</a></h2>
          <div class="fields">
            <label>Supplier name<input name="name" required maxlength="100" value="${esc(s.name)}"></label>
            <label>Contact person<input name="contact" maxlength="100" value="${esc(s.contact ?? '')}"></label>
            <label>Phone<input name="phone" type="tel" maxlength="30" value="${esc(s.phone ?? '')}"></label>
            <label>Email (orders are sent here)<input name="email" type="email" maxlength="200" value="${esc(s.email ?? '')}"></label>
          </div>
          <h2 style="margin-top:18px">Order days</h2>
          <div class="row">${days}</div>
          <p class="mute">On each ticked day, early in the morning, QuickPOS drafts this supplier's order: products that will run out before the next order's delivery, enough to last until the one after, less anything already ordered. It shows under Needs your attention and in the morning email. Nothing is sent until you tap Send.</p>
          <div class="actions"><button type="submit">Save</button></div>
        </form>`);
    }

    app.get('/owner/suppliers/:id', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      return (await supplierPage(o, (req.params as { id: string }).id)) ?? reply.redirect('/owner/orders', 303);
    });

    app.post('/owner/suppliers/:id', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      const f = (req.body ?? {}) as Form;
      const name = (f.name ?? '').trim().slice(0, 100);
      const email = (f.email ?? '').trim().slice(0, 200);
      if (!name) return (await supplierPage(o, id, 'Enter the supplier name.')) ?? reply.redirect('/owner/orders', 303);
      if (email && !isEmail(email)) return (await supplierPage(o, id, 'That email address does not look right.')) ?? reply.redirect('/owner/orders', 303);
      const same = await pool.query(`SELECT 1 FROM suppliers WHERE store_id = $1 AND lower(trim(name)) = lower($2) AND id <> $3`, [o.storeId, name, id]);
      if (same.rowCount) return (await supplierPage(o, id, `There is already a supplier called ${name}.`)) ?? reply.redirect('/owner/orders', 303);
      const t = (v?: string) => (v ?? '').trim().slice(0, 200) || null;
      const days = WEEKDAYS.map((_, i) => i + 1).filter((d) => f[`day${d}`] === '1');
      await pool.query(
        `UPDATE suppliers SET name = $3, contact = $4, phone = $5, email = $6, order_days = $7 WHERE id = $1 AND store_id = $2`,
        [id, o.storeId, name, t(f.contact), t(f.phone), email || null, days],
      );
      const when = days.length ? ` Orders are drafted on ${orderDaysText(days)}.` : '';
      return reply.redirect(`/owner/orders?saved=${encodeURIComponent(`Saved ${name}.${when}`)}`, 303);
    });

    app.post('/owner/orders/:id/ordered', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      await applyQuantities(o, id, (req.body ?? {}) as Form);
      await pool.query(
        `UPDATE purchase_orders SET status = 'ordered', ordered_at = now() WHERE id = $1 AND store_id = $2 AND status = 'draft'
           AND EXISTS (SELECT 1 FROM purchase_order_lines WHERE order_id = $1)`,
        [id, o.storeId],
      );
      return reply.redirect(`/owner/orders/${id}?saved=${encodeURIComponent('Marked as ordered. Receive it here when the delivery arrives.')}`, 303);
    });

    /** Emails the order to the supplier and marks it ordered. */
    app.post('/owner/orders/:id/email', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      await applyQuantities(o, id, (req.body ?? {}) as Form);
      const h = (await pool.query<{ number: number; status: string; supplier: string; email: string | null; note: string | null }>(
        `SELECT o.number, o.status, o.note, s.name AS supplier, s.email FROM purchase_orders o JOIN suppliers s ON s.id = o.supplier_id
          WHERE o.id = $1 AND o.store_id = $2`, [id, o.storeId])).rows[0];
      const back = (msg: string, bad = false) => orderPage(o, id, bad ? undefined : msg, bad ? msg : undefined);
      if (!h || !['draft', 'ordered'].includes(h.status)) return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
      if (!h.email || !isEmail(h.email)) return back('The supplier has no valid email address. Add it under Suppliers.', true);
      if (!mail.mailer) return back('Email is not set up on this server yet (RESEND_API_KEY and ALERT_FROM_EMAIL).', true);
      const lines = (await pool.query<{ name: string; barcode: string | null; quantity: number }>(
        `SELECT p.name, (SELECT min(code) FROM barcodes b WHERE b.product_id = p.id) AS barcode, l.quantity
           FROM purchase_order_lines l JOIN products p ON p.id = l.product_id WHERE l.order_id = $1 ORDER BY p.name`, [id])).rows;
      if (!lines.length) return back('Add products to the order first.', true);
      const store = (await pool.query<{ phone: string | null }>(`SELECT phone FROM stores WHERE id = $1`, [o.storeId])).rows[0];
      const e = orderEmail(o.storeName, h, lines, store?.phone ? `Questions: call ${store.phone}.` : undefined);
      try {
        await mail.mailer.send({ to: [h.email], ...e });
      } catch (err) {
        req.log.warn({ err, orderId: id }, 'order email failed');
        return back(`The email did not send (${err instanceof Error ? err.message : 'error'}). Nothing changed; try again.`, true);
      }
      await pool.query(
        `UPDATE purchase_orders SET emailed_at = now(), emailed_to = $3,
            status = CASE WHEN status = 'draft' THEN 'ordered' ELSE status END,
            ordered_at = COALESCE(ordered_at, now())
          WHERE id = $1 AND store_id = $2`,
        [id, o.storeId, h.email],
      );
      req.log.info({ storeId: o.storeId, by: o.userId, orderId: id }, 'purchase order emailed');
      return reply.redirect(`/owner/orders/${id}?saved=${encodeURIComponent(`Emailed to ${h.email}. Receive it here or on a till when it arrives.`)}`, 303);
    });

    app.post('/owner/orders/:id/cancel', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      await pool.query(`UPDATE purchase_orders SET status = 'cancelled' WHERE id = $1 AND store_id = $2 AND status IN ('draft', 'ordered')`, [id, o.storeId]);
      return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
    });

    /** Receives the delivery once: stock moves for each line and the new cost on each product. */
    app.post('/owner/orders/:id/receive', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      const f = (req.body ?? {}) as Form;
      const done = await inTransaction(pool, (client) =>
        receiveOrder(client, o.storeId, id, (l) => ({
          qty: z.coerce.number().int().min(0).max(100_000).catch(l.quantity).parse(f[`q_${l.id}`]),
          cost: parseMoney(f[`c_${l.id}`]) ?? l.unit_cost_cents,
          expiresOn: parseExpiry(f[`e_${l.id}`]) ?? null,
        }), o.name),
      );
      if (!done) return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
      req.log.info({ storeId: o.storeId, by: o.userId, orderId: id }, 'purchase order received');
      return reply.redirect(`/owner/orders/${id}?saved=${encodeURIComponent('Received. Stock and costs are updated; tills get them at their next sync.')}`, 303);
    });
  };
