import type { FastifyPluginAsync } from 'fastify';
import type pg from 'pg';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { esc, fidField, formId, money, notice, parseMoney, plain } from './html.js';
import { guard, shell } from './backoffice.js';
import type { Owner } from './routes.js';

type Form = Record<string, string | undefined>;
const STATUS: Record<string, string> = { draft: 'Draft', ordered: 'Ordered', received: 'Received', cancelled: 'Cancelled' };

/**
 * Suppliers and purchase orders. An order starts as a draft (by hand, or
 * suggested from what is running low), is marked ordered, and is received:
 * receiving adds the stock and updates each product's cost.
 */
export const orderRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    async function listPage(o: Owner, saved?: string, error?: string) {
      const [suppliers, orders] = await Promise.all([
        pool.query<{ id: string; name: string; contact: string | null; phone: string | null; email: string | null; products: string }>(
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
          ${suppliers.rows.length ? `<div class="scroll"><table><tr><th>Name</th><th>Contact</th><th class="n">Products</th></tr>
            ${suppliers.rows.map((s) => `<tr><td>${esc(s.name)}</td><td>${esc([s.contact, s.phone, s.email].filter(Boolean).join(' · '))}</td><td class="n">${esc(s.products)}</td></tr>`).join('')}</table></div>` : ''}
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
        await pool.query<{ id: string; number: number; status: string; supplier: string; contact: string | null; phone: string | null; email: string | null; created: string; ordered: string | null; received: string | null; note: string | null }>(
          `SELECT o.*, s.name AS supplier, s.contact, s.phone, s.email,
                  to_char(o.created_at AT TIME ZONE $3, 'DD Mon YYYY') AS created,
                  to_char(o.ordered_at AT TIME ZONE $3, 'DD Mon YYYY') AS ordered,
                  to_char(o.received_at AT TIME ZONE $3, 'DD Mon YYYY HH24:MI') AS received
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
          <td class="n">${esc(l.quantity)}</td><td class="n">${money(l.unit_cost_cents)}</td><td class="n">${money(l.quantity * Number(l.unit_cost_cents))}</td>
          <td class="n">${receiving ? `<input form="receive" name="q_${esc(l.id)}" type="number" min="0" max="100000" value="${esc(l.quantity)}" style="width:80px" aria-label="Received">
              <input form="receive" name="c_${esc(l.id)}" inputmode="decimal" value="${esc(plain(l.unit_cost_cents))}" style="width:90px" aria-label="Cost">` : esc(l.received_qty ?? '')}</td>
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
          <span class="mute">Created ${esc(h.created)}${h.ordered ? ` · ordered ${esc(h.ordered)}` : ''}${h.received ? ` · received ${esc(h.received)}` : ''}</span></p>
          ${lines.length ? `<div class="scroll"><table><tr><th>Product</th><th class="n">Qty</th><th class="n">Cost ex GST</th><th class="n">Line</th><th class="n">${receiving ? 'Received qty and cost' : 'Received'}</th><th></th></tr>${lineRows}
            <tr><td><b>Total</b></td><td></td><td></td><td class="n"><b>${money(total)}</b></td><td></td><td></td></tr></table></div>` : '<p class="mute">No products on this order yet.</p>'}
          <div class="actions">
            ${draft && lines.length ? act('ordered', 'Mark as ordered') : ''}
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

    app.post('/owner/orders/:id/ordered', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      await pool.query(
        `UPDATE purchase_orders SET status = 'ordered', ordered_at = now() WHERE id = $1 AND store_id = $2 AND status = 'draft'
           AND EXISTS (SELECT 1 FROM purchase_order_lines WHERE order_id = $1)`,
        [id, o.storeId],
      );
      return reply.redirect(`/owner/orders/${id}?saved=${encodeURIComponent('Marked as ordered. Receive it here when the delivery arrives.')}`, 303);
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
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        const h = await client.query<{ number: number }>(
          `SELECT number FROM purchase_orders WHERE id = $1 AND store_id = $2 AND status = 'ordered' FOR UPDATE`,
          [id, o.storeId],
        );
        if (!h.rows[0]) {
          await client.query('ROLLBACK');
          return reply.redirect(`/owner/orders/${encodeURIComponent(id)}`, 303);
        }
        const lines = (await client.query<{ id: string; product_id: string; quantity: number; unit_cost_cents: string }>(
          `SELECT id, product_id, quantity, unit_cost_cents FROM purchase_order_lines WHERE order_id = $1`, [id],
        )).rows;
        for (const l of lines) {
          const q = z.coerce.number().int().min(0).max(100_000).catch(l.quantity).parse(f[`q_${l.id}`]);
          const c = parseMoney(f[`c_${l.id}`]) ?? Number(l.unit_cost_cents);
          await client.query(`UPDATE purchase_order_lines SET received_qty = $2, unit_cost_cents = $3 WHERE id = $1`, [l.id, q, c]);
          if (q > 0) {
            await client.query(
              `INSERT INTO stock_movements (store_id, product_id, quantity, reason, ref_id, client_id, note, staff_name, unit_cost_cents)
               VALUES ($1, $2, $3, 'receive', $4, $5, $6, $7, $8)`,
              [o.storeId, l.product_id, q, id, `po-${id}-${l.id}`, `PO ${h.rows[0].number}`, o.name, c],
            );
            await client.query(`UPDATE products SET cost_cents = $3, updated_at = clock_timestamp() WHERE id = $1 AND store_id = $2 AND cost_cents <> $3`, [
              l.product_id, o.storeId, c,
            ]);
          }
        }
        await client.query(`UPDATE purchase_orders SET status = 'received', received_at = now() WHERE id = $1`, [id]);
        await client.query('COMMIT');
      } catch (e) {
        await client.query('ROLLBACK').catch(() => {});
        throw e;
      } finally {
        client.release();
      }
      req.log.info({ storeId: o.storeId, by: o.userId, orderId: id }, 'purchase order received');
      return reply.redirect(`/owner/orders/${id}?saved=${encodeURIComponent('Received. Stock and costs are updated; tills get them at their next sync.')}`, 303);
    });
  };
