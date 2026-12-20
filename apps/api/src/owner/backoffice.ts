import type { FastifyPluginAsync, FastifyReply, FastifyRequest } from 'fastify';
import type pg from 'pg';
import { randomUUID } from 'node:crypto';
import { z } from 'zod';
import { costFloorCents, isBelowCost, marginBasisPoints } from '../core/money.js';
import { changeEmail, MIN_PASSWORD, setPassword } from '../auth/accounts.js';
import { verifyPassword } from '../auth/crypto.js';
import { saveMember, saveOffer } from '../routes/loyalty.js';
import { inTransaction } from '../db/pool.js';

/** "7.5" → 750 basis points; empty → 0; anything outside 0–50% → undefined. */
export function parsePct(text: string | undefined): number | undefined {
  const t = (text ?? '').trim().replace(/%$/, '').trim();
  if (!t) return 0;
  if (!/^\d{1,2}(\.\d{1,2})?$/.test(t)) return undefined;
  const bp = Math.round(Number(t) * 100);
  return bp <= 5000 ? bp : undefined;
}

/** 750 → "7.5". */
const pctNum = (bp: number) => String(bp / 100);
import { saveProduct } from '../routes/products.js';
import { esc, money, notice, page, parseMoney, plain, fidField, formId } from './html.js';
import { nav, type NavItem, type Owner, ownerOf, sameOrigin, signOut } from './routes.js';

type Form = Record<string, string | undefined>;

/** Signed-in owner, or a redirect to sign-in (and for posts, a same-site check). */
export async function guard(pool: pg.Pool, req: FastifyRequest, reply: FastifyReply, post = false) {
  const o = await ownerOf(pool, req);
  if (!o || (post && !sameOrigin(req))) {
    reply.redirect('/owner', 303);
    return undefined;
  }
  reply.type('text/html; charset=utf-8');
  return o;
}

export const shell = (o: Owner, on: NavItem, title: string, body: string, search?: { action: string; q: string; placeholder: string }, refreshSeconds?: number) =>
  page(
    `${title} · ${o.storeName}`,
    `<header><h1>${esc(o.storeName)}</h1>${nav(on)}
      ${signOut(o)}</header><main>${search ? searchBar(search) : ''}${body}</main>`,
    refreshSeconds,
  );

/** A search box at the top of the page, where owners look for it. */
const searchBar = (s: { action: string; q: string; placeholder: string }) =>
  `<form class="searchbar" method="get" action="${s.action}" role="search">
    <input type="search" name="q" value="${esc(s.q)}" placeholder="Search: ${esc(s.placeholder)}" aria-label="${esc(s.placeholder)}">
    <button type="submit">Search</button>${s.q ? ` <a class="btn" href="${s.action}">Clear</a>` : ''}</form>`;

export const like = (q: string) => q.replace(/[\\%_]/g, (c) => '\\' + c);
const pct = (bp: number | null) => (bp == null ? '' : `${(bp / 100).toFixed(1)}%`);
const qs = (v: unknown) => z.string().trim().max(200).catch('').parse(v);

interface ProductRow {
  id: string;
  name: string;
  category: string | null;
  price_cents: string;
  cost_cents: string;
  member_price_cents: string | null;
  gst_free: boolean;
  age_restricted: boolean;
  active: boolean;
  reorder_at: number | null;
  supplier_id: string | null;
  sold_by_weight: boolean;
  pack_of: string | null;
  pack_units: number | null;
  pack_name?: string | null;
  barcodes: string[];
}

export const backOfficeRoutes =
  (pool: pg.Pool): FastifyPluginAsync =>
  async (app) => {
    // ---- products -------------------------------------------------------
    app.get('/owner/products', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const query = req.query as Form;
      const q = qs(query.q);
      const show = z.enum(['active', 'hidden']).catch('active').parse(query.show);
      const { rows } = await pool.query<ProductRow>(
        `SELECT p.*, (SELECT name FROM products s WHERE s.id = p.pack_of) AS pack_name,
                COALESCE(array_agg(b.code ORDER BY b.code) FILTER (WHERE b.code IS NOT NULL), '{}') AS barcodes
           FROM products p LEFT JOIN barcodes b ON b.product_id = p.id
          WHERE p.store_id = $1 AND p.active = $3
            AND ($2 = '' OR p.name ILIKE '%' || $2 || '%' OR p.category ILIKE '%' || $2 || '%'
                 OR p.id IN (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $4))
          GROUP BY p.id ORDER BY p.name LIMIT 500`,
        [o.storeId, like(q), show === 'active', q],
      );
      const list = rows
        .map((p) => {
          const m = marginBasisPoints(Number(p.price_cents), Number(p.cost_cents), p.gst_free);
          return `<tr><td><a href="/owner/products/edit?id=${encodeURIComponent(p.id)}">${esc(p.name)}</a>
            ${p.age_restricted ? ' <span class="tag low">18+</span>' : ''}${p.gst_free ? ' <span class="tag">GST-free</span>' : ''}${p.sold_by_weight ? ' <span class="tag">per kg</span>' : ''}
            ${p.pack_of ? ` <span class="tag">${p.pack_units} × ${esc(p.pack_name ?? 'single')}</span>` : ''}
            <div class="mute small" style="margin:0">${esc(p.category ?? '')}${p.barcodes.length ? ` · ${esc(p.barcodes.join(', '))}` : ''}</div></td>
            <td class="n">${money(p.price_cents)}</td><td class="n">${p.member_price_cents == null ? '' : money(p.member_price_cents)}</td>
            <td class="n">${money(p.cost_cents)}</td><td class="n ${m != null && m < 0 ? 'bad' : ''}">${pct(m)}</td></tr>`;
        })
        .join('');
      return shell(
        o,
        'products',
        'Products',
        `${notice(query.saved ? `Saved ${query.saved}. Tills pick it up at their next sync.` : undefined)}
        <section class="card"><h2>${show === 'active' ? 'Products' : 'Hidden products'} (${rows.length}${rows.length === 500 ? '+' : ''})
          <a class="small" href="/owner/products?show=${show === 'active' ? 'hidden' : 'active'}">${show === 'active' ? 'Show hidden' : 'Show on sale'}</a></h2>
          <div class="actions" style="margin:0 0 12px"><a class="btn" href="/owner/products/edit">Add product</a>
            <a class="btn" href="/owner/products/costs">Cost changes</a><a class="btn" href="/owner/labels">Print shelf labels</a></div>
          ${rows.length ? `<div class="scroll"><table><tr><th>Product</th><th class="n">Price</th><th class="n">Member</th><th class="n">Cost ex GST</th><th class="n">Margin</th></tr>${list}</table></div>` : '<p class="mute">No products found.</p>'}
        </section>`,
        { action: '/owner/products', q, placeholder: 'Name, category or barcode' },
      );
    });

    async function productForm(o: Owner, p: Partial<ProductRow> & { barcodes?: string[] }, error?: string, needsTick = false) {
      const suppliers = (await pool.query<{ id: string; name: string }>(`SELECT id, name FROM suppliers WHERE store_id = $1 ORDER BY name`, [o.storeId])).rows;
      const v = (x: unknown) => esc(x ?? '');
      return shell(
        o,
        'products',
        p.id ? `Edit ${p.name}` : 'Add product',
        `${notice(error, true)}<form class="card" method="post" action="/owner/products">
          <h2>${p.id ? `Edit ${esc(p.name)}` : 'Add product'}</h2>
          <input type="hidden" name="id" value="${v(p.id)}">${p.id ? '' : fidField()}
          <div class="fields">
            <label>Name<input name="name" required maxlength="200" value="${v(p.name)}"></label>
            <label>Category<input name="category" maxlength="100" value="${v(p.category)}"></label>
            <label>Barcodes (comma between)<input name="barcodes" value="${v((p.barcodes ?? []).join(', '))}"></label>
            <label>Sell price incl GST<input name="price" inputmode="decimal" required value="${v(plain(p.price_cents))}"></label>
            <label>Cost ex GST<input name="cost" inputmode="decimal" required value="${v(plain(p.cost_cents))}"></label>
            <label>Member price (optional)<input name="memberPrice" inputmode="decimal" value="${v(plain(p.member_price_cents))}"></label>
            <label>Low stock alert at (optional)<input name="reorderAt" type="number" min="0" value="${v(p.reorder_at)}"></label>
            <label>Pack of (barcode or name of the single)<input name="packOf" maxlength="200" value="${v(p.pack_name ?? '')}"></label>
            <label>Singles in the pack<input name="packUnits" type="number" min="2" max="1000" value="${v(p.pack_units)}"></label>
            <label>Supplier<select name="supplierId"><option value="">None</option>${suppliers.map((s) => `<option value="${esc(s.id)}"${s.id === p.supplier_id ? ' selected' : ''}>${esc(s.name)}</option>`).join('')}</select></label>
          </div>
          <div class="actions">
            <label class="check"><input type="checkbox" name="gstFree" value="1"${p.gst_free ? ' checked' : ''}> GST-free</label>
            <label class="check"><input type="checkbox" name="ageRestricted" value="1"${p.age_restricted ? ' checked' : ''}> 18+ only (ID check)</label>
            <label class="check"><input type="checkbox" name="soldByWeight" value="1"${p.sold_by_weight ? ' checked' : ''}> Sold by weight (prices and cost per kg)</label>
            <label class="check"><input type="checkbox" name="active" value="1"${p.active === false ? '' : ' checked'}> On sale</label>
            ${needsTick ? '<label class="check bad"><input type="checkbox" name="belowCost" value="1"> Yes, sell below cost</label>' : ''}
          </div>
          <p class="mute">A pack (carton, six-pack) sells from the single's stock: selling one carton of 24 takes 24 singles off.</p>
          <div class="actions"><button type="submit">Save</button><a class="btn" href="/owner/products">Cancel</a></div>
        </form>`,
      );
    }

    app.get('/owner/products/edit', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const id = qs((req.query as Form).id);
      if (!id) return productForm(o, {});
      const { rows } = await pool.query<ProductRow>(
        `SELECT p.*, (SELECT name FROM products s WHERE s.id = p.pack_of) AS pack_name,
                COALESCE(array_agg(b.code ORDER BY b.code) FILTER (WHERE b.code IS NOT NULL), '{}') AS barcodes
           FROM products p LEFT JOIN barcodes b ON b.product_id = p.id WHERE p.store_id = $1 AND p.id = $2 GROUP BY p.id`,
        [o.storeId, id],
      );
      return rows[0] ? productForm(o, rows[0]) : reply.redirect('/owner/products', 303);
    });

    app.post('/owner/products', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const price = parseMoney(f.price);
      const cost = parseMoney(f.cost);
      const member = f.memberPrice?.trim() ? parseMoney(f.memberPrice) : null;
      const reorder = f.reorderAt?.trim() ? Number(f.reorderAt) : null;
      const barcodes = (f.barcodes ?? '').split(/[,\s]+/).map((b) => b.trim()).filter(Boolean);
      const draft = {
        id: f.id || undefined,
        name: f.name?.trim() ?? '',
        category: f.category?.trim() || null,
        price_cents: f.price ?? '',
        cost_cents: f.cost ?? '',
        member_price_cents: f.memberPrice ?? null,
        gst_free: f.gstFree === '1',
        age_restricted: f.ageRestricted === '1',
        active: f.active === '1',
        reorder_at: reorder,
        supplier_id: f.supplierId || null,
        sold_by_weight: f.soldByWeight === '1',
        pack_of: null as string | null,
        pack_name: f.packOf?.trim() || null,
        pack_units: f.packUnits?.trim() ? Number(f.packUnits) : null,
        barcodes,
      };
      const redo = (msg: string, tick = false) =>
        productForm(o, { ...draft, price_cents: price ?? '', cost_cents: cost ?? '', member_price_cents: member == null ? null : String(member ?? '') } as never, msg, tick);
      if (!draft.name) return redo('Enter a name.');
      if (price === undefined || cost === undefined) return redo('Enter the sell price and cost as dollars, like 3.50.');
      if (member === undefined) return redo('Member price must be dollars, like 3.00, or blank.');
      if (reorder != null && !(Number.isInteger(reorder) && reorder >= 0 && reorder <= 1_000_000)) return redo('Low stock alert must be a whole number from 0 to 1,000,000.');
      if (draft.pack_name) {
        if (!(Number.isInteger(draft.pack_units) && draft.pack_units! >= 2 && draft.pack_units! <= 1000))
          return redo('Enter how many singles are in the pack (2 or more).');
        if (draft.sold_by_weight) return redo('A pack cannot be sold by weight.');
        const single = await pool.query<{ id: string }>(
          `SELECT id FROM products WHERE store_id = $1 AND pack_of IS NULL AND id <> $3
              AND (lower(name) = lower($2) OR id IN (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $2)) LIMIT 2`,
          [o.storeId, draft.pack_name, draft.id ?? ''],
        );
        if (single.rows.length !== 1)
          return redo(single.rows.length ? 'More than one product has that name. Use the single\'s barcode.' : 'No single product with that name or barcode.');
        draft.pack_of = single.rows[0]!.id;
      }
      const below = isBelowCost(price, cost, draft.gst_free) || (member != null && isBelowCost(member, cost, draft.gst_free));
      if (below && f.belowCost !== '1') return redo('This price is below cost. Tick the box to confirm.', true);
      const id = draft.id ?? formId(f);
      const client = await pool.connect();
      try {
        await client.query('BEGIN');
        const dup = await client.query<{ name: string }>(
          `SELECT p.name FROM barcodes b JOIN products p ON p.id = b.product_id WHERE b.store_id = $1 AND b.code = ANY($2) AND b.product_id <> $3 LIMIT 1`,
          [o.storeId, barcodes, id],
        );
        if (dup.rows[0]) {
          await client.query('ROLLBACK');
          return redo(`A barcode is already used by ${dup.rows[0].name}.`);
        }
        const ok = await saveProduct(client, o.storeId, {
          id,
          name: draft.name,
          category: draft.category,
          priceCents: price,
          costCents: cost,
          memberPriceCents: member,
          gstFree: draft.gst_free,
          barcodes,
          active: draft.active,
          reorderAt: reorder,
          ageRestricted: draft.age_restricted,
          soldByWeight: draft.sold_by_weight,
          packOf: draft.pack_of,
          packUnits: draft.pack_of ? draft.pack_units : null,
        });
        if (!ok) throw new Error('product belongs to another store');
        await client.query(`UPDATE products SET supplier_id = (SELECT id FROM suppliers WHERE id = $2 AND store_id = $3) WHERE id = $1`, [
          id,
          draft.supplier_id,
          o.storeId,
        ]);
        await client.query('COMMIT');
      } catch (e) {
        await client.query('ROLLBACK').catch(() => {});
        throw e;
      } finally {
        client.release();
      }
      req.log.info({ storeId: o.storeId, by: o.userId, productId: id }, 'product saved on owner page');
      return reply.redirect(`/owner/products?saved=${encodeURIComponent(draft.name)}`, 303);
    });

    // ---- offers -----------------------------------------------------------
    app.get('/owner/offers', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      return offersPage(o, (req.query as Form).saved);
    });

    async function offersPage(o: Owner, saved?: string, error?: string, form: Form = {}) {
      const [offers, products] = await Promise.all([
        pool.query<{ id: string; name: string; price_cents: string; shelf: string; cost_cents: string; label: string; members_only: boolean; show_on_receipt: boolean; starts: string | null; ends: string | null; live: boolean; buy_quantity: number; names: string[] | null }>(
          `SELECT o.id, p.name, o.price_cents, o.buy_quantity,
                  (SELECT array_agg(x.name ORDER BY x.name) FROM products x WHERE x.id = ANY(o.product_ids)) AS names, p.price_cents AS shelf, p.cost_cents, o.label, o.members_only, o.show_on_receipt,
                  to_char(o.starts_at AT TIME ZONE $2, 'DD Mon HH24:MI') AS starts, to_char(o.ends_at AT TIME ZONE $2, 'DD Mon HH24:MI') AS ends,
                  (o.starts_at IS NULL OR o.starts_at <= now()) AS live
             FROM offers o JOIN products p ON p.id = o.product_id
            WHERE o.store_id = $1 AND o.active AND (o.ends_at IS NULL OR o.ends_at > now())
            ORDER BY o.ends_at NULLS LAST, p.name`,
          [o.storeId, o.tz],
        ),
        pool.query<{ name: string }>(`SELECT name FROM products WHERE store_id = $1 AND active ORDER BY name LIMIT 3000`, [o.storeId]),
      ]);
      const rows = offers.rows
        .map(
          (r) => `<tr><td>${r.buy_quantity > 1 ? `Any ${r.buy_quantity}: ${esc((r.names ?? []).join(', '))}` : esc(r.name)}<div class="mute small" style="margin:0">${[r.label ? esc(r.label) : '', r.members_only ? 'members only' : '', r.show_on_receipt ? 'name on receipt' : 'not on receipt'].filter(Boolean).join(' · ')}</div></td>
          <td class="n">${r.buy_quantity > 1 ? `${r.buy_quantity} for ${money(r.price_cents)}` : `${money(r.price_cents)} <span class="mute">was ${money(r.shelf)}</span>`}</td>
          <td>${r.live ? '<span class="ok">On now</span>' : `Starts ${esc(r.starts)}`}</td><td>${esc(r.ends ?? 'No end')}</td>
          <td><form class="inline" method="post" action="/owner/offers/${encodeURIComponent(r.id)}/end"><button class="danger" type="submit">End</button></form></td></tr>`,
        )
        .join('');
      const v = (k: string) => esc(form[k] ?? '');
      return shell(
        o,
        'offers',
        'Offers',
        `${notice(saved)}${notice(error, true)}
        <section class="card"><h2>Running and coming up (${offers.rows.length})</h2>
          ${offers.rows.length ? `<div class="scroll"><table><tr><th>Product</th><th class="n">Price</th><th>Starts</th><th>Ends</th><th></th></tr>${rows}</table></div>` : '<p class="mute">No offers right now.</p>'}
        </section>
        <form class="card" method="post" action="/owner/offers"><h2>New offer</h2>${fidField()}
          <datalist id="products">${products.rows.map((p) => `<option value="${esc(p.name)}">`).join('')}</datalist>
          <div class="fields">
            <label>Product (name or barcode)<input name="product" list="products" required value="${v('product')}"></label>
            <label>Offer price incl GST<input name="price" inputmode="decimal" required value="${v('price')}"></label>
            <label>Offer name for staff (optional)<input name="label" maxlength="60" value="${v('label')}" placeholder="Member special"></label>
            <label>From (first day)<input name="starts" type="date" value="${v('starts')}"></label>
            <label>To (last day)<input name="ends" type="date" value="${v('ends')}"></label>
          </div>
          <p class="mute small">Pick any date range. Leave From empty to start now, and To empty for no end date.</p>
          <div class="actions"><label class="check"><input type="checkbox" name="membersOnly" value="1"${form.product && form.membersOnly !== '1' ? '' : ' checked'}> Members only</label>
            <label class="check"><input type="checkbox" name="showOnReceipt" value="1"${form.showOnReceipt === '1' ? ' checked' : ''}> Print the offer name on the receipt</label></div>
          <p class="mute">An offer never sells below cost: a lower price is raised to the lowest price that covers cost. Daily near-expiry offers can also be made on a till.</p>
          <div class="actions"><button type="submit">Save offer</button></div>
        </form>
        <form class="card" method="post" action="/owner/offers/multibuy"><h2>New multi-buy deal</h2>${fidField()}
          <p class="mute">Like "2 for $5" or "any 6 beers for $30". Mix and match: any of the products below count towards the deal.</p>
          <div class="fields">
            <label>Buy this many<input name="buy" type="number" min="2" max="99" required value="${esc(form.buy ?? '2')}"></label>
            <label>For (total incl GST)<input name="price" inputmode="decimal" required value="${form.buy ? v('price') : ''}"></label>
            <label>Deal name (optional)<input name="label" maxlength="60" value="${esc(form.buy ? (form.label ?? '') : '')}" placeholder="2 for $5"></label>
            <label>From (first day)<input name="starts" type="date" value="${form.buy ? v('starts') : ''}"></label>
            <label>To (last day)<input name="ends" type="date" value="${form.buy ? v('ends') : ''}"></label>
          </div>
          <div class="fields" style="margin-top:12px"><label>Products, one name or barcode per line, or a category as "category: Beer"
            <textarea name="products" rows="5" required style="width:100%;margin-top:4px;font:inherit;border:1px solid var(--line);border-radius:8px;padding:8px 10px">${form.buy ? v('products') : ''}</textarea></label></div>
          <div class="actions"><label class="check"><input type="checkbox" name="membersOnly" value="1"${form.buy && form.membersOnly === '1' ? ' checked' : ''}> Members only</label>
            <label class="check"><input type="checkbox" name="showOnReceipt" value="1"${form.buy && form.showOnReceipt === '1' ? ' checked' : ''}> Print the deal name on the receipt</label></div>
          <p class="mute">A deal never sells below cost: each set is raised to cover the cost of the items in it.</p>
          <div class="actions"><button type="submit">Save deal</button></div>
        </form>`,
      );
    }

    app.post('/owner/offers', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const name = (f.product ?? '').trim();
      const found = await pool.query<{ id: string; name: string; price_cents: string; cost_cents: string; gst_free: boolean }>(
        `SELECT id, name, price_cents, cost_cents, gst_free FROM products
          WHERE store_id = $1 AND active AND (lower(name) = lower($2) OR id IN (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $2))
          LIMIT 2`,
        [o.storeId, name],
      );
      if (found.rows.length !== 1) return offersPage(o, undefined, found.rows.length ? 'More than one product has that name. Use its barcode.' : 'No product with that name or barcode.', f);
      const p = found.rows[0]!;
      const price = parseMoney(f.price);
      if (price === undefined) return offersPage(o, undefined, 'Enter the offer price as dollars, like 2.50.', f);
      if (price >= Number(p.price_cents)) return offersPage(o, undefined, `An offer must be cheaper than the shelf price (${money(p.price_cents)}).`, f);
      const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional().catch(undefined);
      const starts = date.parse(f.starts || undefined);
      const ends = date.parse(f.ends || undefined);
      const at = async (d: string | undefined, addDays: number) =>
        d ? (await pool.query<{ t: Date }>(`SELECT (($1::date + $3::int)::timestamp AT TIME ZONE $2) AS t`, [d, o.tz, addDays])).rows[0]!.t.toISOString() : null;
      const offer = {
        id: formId(f),
        productId: p.id,
        priceCents: price,
        label: (f.label ?? '').trim(),
        showOnReceipt: f.showOnReceipt === '1',
        membersOnly: f.membersOnly === '1',
        startsAt: await at(starts, 0),
        endsAt: await at(ends, 1),
        active: true,
        buyQuantity: 1,
        productIds: [],
      };
      const err = await inTransaction(pool, (c) => saveOffer(c, o.storeId, offer), (e) => !e);
      if (err) return offersPage(o, undefined, err, f);
      const floor = costFloorCents(Number(p.cost_cents), p.gst_free);
      const raised = price < floor ? ` It was below cost, so it sells at ${money(floor)}.` : '';
      return reply.redirect(`/owner/offers?saved=${encodeURIComponent(`Offer saved for ${p.name}.${raised}`)}`, 303);
    });

    app.post('/owner/offers/multibuy', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const fail = (msg: string) => offersPage(o, undefined, msg, { ...f, buy: f.buy || '2' });
      const buy = Number(f.buy);
      if (!(Number.isInteger(buy) && buy >= 2 && buy <= 99)) return fail('Enter how many to buy (2 to 99).');
      const price = parseMoney(f.price);
      if (price === undefined || price <= 0) return fail('Enter the deal price as dollars, like 5.00.');
      const ids = new Set<string>();
      for (const raw of (f.products ?? '').split(/\r?\n/).map((x) => x.trim()).filter(Boolean)) {
        const cat = /^category:\s*(.+)$/i.exec(raw);
        const found = await pool.query<{ id: string }>(
          cat
            ? `SELECT id FROM products WHERE store_id = $1 AND active AND lower(category) = lower($2) AND NOT sold_by_weight LIMIT 200`
            : `SELECT id FROM products WHERE store_id = $1 AND active AND NOT sold_by_weight
                 AND (lower(name) = lower($2) OR id IN (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $2)) LIMIT 2`,
          [o.storeId, cat ? cat[1]!.trim() : raw],
        );
        if (found.rows.length === 0) return fail(`Nothing found for "${raw}".`);
        if (!cat && found.rows.length > 1) return fail(`More than one product is called "${raw}". Use its barcode.`);
        for (const r of found.rows) ids.add(r.id);
      }
      if (ids.size === 0) return fail('List at least one product.');
      if (ids.size > 200) return fail('A deal can cover up to 200 products.');
      const date = z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional().catch(undefined);
      const at = async (d: string | undefined, addDays: number) =>
        d ? (await pool.query<{ t: Date }>(`SELECT (($1::date + $3::int)::timestamp AT TIME ZONE $2) AS t`, [d, o.tz, addDays])).rows[0]!.t.toISOString() : null;
      const list = [...ids];
      const offer = {
        id: formId(f),
        productId: list[0]!,
        productIds: list,
        buyQuantity: buy,
        priceCents: price,
        label: (f.label ?? '').trim() || `${buy} for ${money(price)}`,
        showOnReceipt: f.showOnReceipt === '1',
        membersOnly: f.membersOnly === '1',
        startsAt: await at(date.parse(f.starts || undefined), 0),
        endsAt: await at(date.parse(f.ends || undefined), 1),
        active: true,
      };
      const err = await inTransaction(pool, (c) => saveOffer(c, o.storeId, offer), (e) => !e);
      if (err) return fail(err);
      return reply.redirect(`/owner/offers?saved=${encodeURIComponent(`Deal saved: ${offer.label} on ${list.length} product${list.length === 1 ? '' : 's'}.`)}`, 303);
    });

    app.post('/owner/offers/:id/end', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      await pool.query(`UPDATE offers SET active = false, updated_at = clock_timestamp() WHERE id = $1 AND store_id = $2`, [
        (req.params as { id: string }).id,
        o.storeId,
      ]);
      return reply.redirect('/owner/offers?saved=Offer%20ended', 303);
    });

    // ---- members ----------------------------------------------------------
    async function membersPage(o: Owner, q: string, saved?: string, error?: string, form: Form = {}, removed?: { id: string; name: string }) {
      const { rows } = await pool.query<{ id: string; name: string; phone: string | null; email: string | null; card_code: string | null; discount_bp: number; joined: string; visits: string; spent: string | null }>(
        `SELECT m.id, m.name, m.phone, m.email, m.card_code, m.discount_bp, to_char(m.created_at AT TIME ZONE $3, 'DD Mon YYYY') AS joined,
                count(s.id) AS visits, sum(s.total_cents) AS spent
           FROM members m LEFT JOIN sales s ON s.member_id = m.id AND s.store_id = m.store_id AND s.status = 'completed'
                AND s.created_at > now() - interval '90 days'
          WHERE m.store_id = $1 AND m.active AND ($2 = '' OR m.name ILIKE '%' || $2 || '%' OR m.phone_digits LIKE '%' || regexp_replace($2, '[^0-9]', '', 'g') || '%' AND regexp_replace($2, '[^0-9]', '', 'g') <> '' OR m.card_code = $2)
          GROUP BY m.id ORDER BY m.name LIMIT 500`,
        [o.storeId, like(q), o.tz],
      );
      const count = (await pool.query<{ n: string }>(`SELECT count(*) AS n FROM members WHERE store_id = $1 AND active`, [o.storeId])).rows[0]!.n;
      const list = rows
        .map(
          (m) => `<tr><td>${esc(m.name)}<div class="mute small" style="margin:0">${esc([m.phone, m.email].filter(Boolean).join(' · '))}</div></td>
          <td>${esc(m.card_code ?? '')}</td>
          <td><form class="inline" method="post" action="/owner/members/${encodeURIComponent(m.id)}/discount"><input name="discount" inputmode="decimal" size="4" style="width:5em" value="${m.discount_bp ? esc(pctNum(m.discount_bp)) : ''}" placeholder="0" aria-label="Discount % for ${esc(m.name)}">% <button class="ghost" type="submit">Set</button></form></td>
          <td>${esc(m.joined)}</td><td class="n">${esc(m.visits)}</td><td class="n">${money(m.spent)}</td>
          <td><form class="inline" method="post" action="/owner/members/${encodeURIComponent(m.id)}/remove"><button class="ghost" type="submit" aria-label="Remove ${esc(m.name)}">Remove</button></form></td></tr>`,
        )
        .join('');
      const v = (k: string) => esc(form[k] ?? '');
      return shell(
        o,
        'members',
        'Members',
        `${notice(saved)}${notice(error, true)}
        ${removed ? `<form class="card" method="post" action="/owner/members/${encodeURIComponent(removed.id)}/restore">
          <p>Removed ${esc(removed.name)}. Their past sales stay in your reports. <button class="ghost" type="submit">Undo</button></p></form>` : ''}
        <div class="tiles"><div class="tile"><b>${esc(count)}</b><span>Members</span></div></div>
        <section class="card"><h2>${q ? `Members matching "${esc(q)}"` : 'Members'}</h2>
          ${rows.length ? `<div class="scroll"><table><tr><th>Name</th><th>Card</th><th>Discount</th><th>Joined</th><th class="n">Visits (90 days)</th><th class="n">Spent (90 days)</th><th></th></tr>${list}</table></div>` : '<p class="mute">No members yet. Sign customers up at the till, or add them here.</p>'}
        </section>
        <form class="card" method="post" action="/owner/members"><h2>Add member</h2>${fidField()}
          <div class="fields">
            <label>Name<input name="name" required maxlength="100" value="${v('name')}"></label>
            <label>Mobile<input name="phone" type="tel" maxlength="30" value="${v('phone')}"></label>
            <label>Email<input name="email" type="email" maxlength="200" value="${v('email')}"></label>
            <label>Member card number<input name="cardCode" maxlength="64" value="${v('cardCode')}"></label>
            <label>Member discount % (optional)<input name="discount" inputmode="decimal" maxlength="5" value="${v('discount')}" placeholder="e.g. 5"></label>
          </div>
          <p class="mute small">A member discount comes off the shelf price of every item. The till uses whichever is lowest: the discount, the member price or an offer. It never goes below cost.</p>
          <div class="actions"><button type="submit">Add member</button></div>
        </form>`,
        { action: '/owner/members', q, placeholder: 'Name, phone or card' },
      );
    }

    app.get('/owner/members', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      const query = req.query as Form;
      return membersPage(o, qs(query.q), query.saved);
    });

    app.post('/owner/members', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      if (!f.name?.trim()) return membersPage(o, '', undefined, 'Enter a name.', f);
      const discountBp = parsePct(f.discount);
      if (discountBp === undefined) return membersPage(o, '', undefined, 'Discount is a percent from 0 to 50, like 5 or 7.5.', f);
      const memberId = formId(f);
      const phoneDigits = (f.phone ?? '').replace(/[^0-9]/g, '');
      if (f.phone?.trim() && phoneDigits.length < 8) return membersPage(o, '', undefined, 'That phone number looks short.', f);
      if (phoneDigits) {
        const taken = await pool.query(`SELECT 1 FROM members WHERE store_id = $1 AND phone_digits = $2 AND active AND id <> $3`, [o.storeId, phoneDigits, memberId]);
        if (taken.rowCount) return membersPage(o, '', undefined, 'A member already has this phone number.', f);
      }
      const email = (f.email ?? '').trim();
      if (email) {
        const taken = await pool.query(`SELECT 1 FROM members WHERE store_id = $1 AND lower(email) = lower($2) AND active AND id <> $3`, [o.storeId, email, memberId]);
        if (taken.rowCount) return membersPage(o, '', undefined, 'A member already has this email.', f);
      }
      const name = f.name.trim().slice(0, 100);
      const member = {
        id: memberId,
        name,
        phone: f.phone?.trim() || null,
        email: f.email?.trim() || null,
        cardCode: f.cardCode?.trim() || null,
        active: true,
        discountBp,
      };
      const err = await inTransaction(pool, (c) => saveMember(c, o.storeId, member), (e) => !e);
      if (err) return membersPage(o, '', undefined, err, f);
      return reply.redirect(`/owner/members?saved=${encodeURIComponent(`Added ${name}`)}`, 303);
    });

    // Remove = hide from tills and lists (archive); sales history keeps the member.
    for (const [action, active] of [['remove', false], ['restore', true]] as const) {
      app.post(`/owner/members/:id/${action}`, async (req, reply) => {
        const o = await guard(pool, req, reply, true);
        if (!o) return;
        const { id } = req.params as { id: string };
        const r = await pool.query<{ name: string }>(
          `UPDATE members SET active = $3, updated_at = clock_timestamp() WHERE id = $1 AND store_id = $2 RETURNING name`,
          [id, o.storeId, active],
        );
        if (!r.rows[0]) return membersPage(o, '', undefined, 'That member was not found.');
        if (active) return reply.redirect(`/owner/members?saved=${encodeURIComponent(`${r.rows[0].name} is back.`)}`, 303);
        return membersPage(o, '', undefined, undefined, {}, { id, name: r.rows[0].name });
      });
    }

    app.post('/owner/members/:id/discount', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const { id } = req.params as { id: string };
      const discountBp = parsePct(((req.body ?? {}) as Form).discount);
      if (discountBp === undefined) return membersPage(o, '', undefined, 'Discount is a percent from 0 to 50, like 5 or 7.5.');
      const r = await pool.query<{ name: string }>(
        `UPDATE members SET discount_bp = $3, updated_at = clock_timestamp() WHERE id = $1 AND store_id = $2 AND active RETURNING name`,
        [id, o.storeId, discountBp],
      );
      if (!r.rows[0]) return membersPage(o, '', undefined, 'That member was not found.');
      const msg = discountBp ? `${r.rows[0].name} now gets ${pctNum(discountBp)}% off.` : `${r.rows[0].name} has no member discount now.`;
      return reply.redirect(`/owner/members?saved=${encodeURIComponent(msg)}`, 303);
    });

    // ---- account ----------------------------------------------------------
    async function accountPage(o: Owner, saved?: string, error?: string) {
      const email = (await pool.query<{ email: string }>(`SELECT email FROM users WHERE id = $1`, [o.userId])).rows[0]?.email ?? '';
      return shell(
        o,
        'sales',
        'Account',
        `${notice(saved)}${notice(error, true)}
        <form class="card" method="post" action="/owner/account"><h2>Your sign-in</h2>
          <div class="fields">
            <label>Email<input name="email" type="email" autocomplete="username" required value="${esc(email)}"></label>
            <label>New password (blank: keep it)<input name="password" type="password" autocomplete="new-password" minlength="${MIN_PASSWORD}"></label>
            <label>New password again<input name="confirm" type="password" autocomplete="new-password"></label>
            <label>Current password<input name="current" type="password" autocomplete="current-password" required></label>
          </div>
          <p class="mute">Passwords need at least ${MIN_PASSWORD} characters. Changing the password signs this page out everywhere; tills stay connected.</p>
          <div class="actions"><button type="submit">Save</button></div>
        </form>`,
      );
    }

    app.get('/owner/account', async (req, reply) => {
      const o = await guard(pool, req, reply);
      if (!o) return;
      return accountPage(o, (req.query as Form).saved);
    });

    app.post('/owner/account', async (req, reply) => {
      const o = await guard(pool, req, reply, true);
      if (!o) return;
      const f = (req.body ?? {}) as Form;
      const u = (await pool.query<{ email: string; password_hash: string }>(`SELECT email, password_hash FROM users WHERE id = $1`, [o.userId])).rows[0];
      if (!u || !(await verifyPassword(f.current ?? '', u.password_hash))) return accountPage(o, undefined, 'Current password is wrong.');
      const email = (f.email ?? '').trim();
      if (email && email.toLowerCase() !== u.email.toLowerCase()) {
        const r = await changeEmail(pool, u.email, email);
        if (r !== 'ok') return accountPage(o, undefined, r === 'taken' ? 'Another account uses that email.' : 'Enter a valid email.');
      }
      if (f.password) {
        if (f.password !== f.confirm) return accountPage(o, undefined, 'The new passwords do not match.');
        if (f.password.length < MIN_PASSWORD) return accountPage(o, undefined, `The new password needs at least ${MIN_PASSWORD} characters.`);
        await setPassword(pool, email || u.email, f.password);
        req.log.info({ by: o.userId }, 'owner password changed');
        return reply.redirect('/owner', 303);
      }
      return reply.redirect('/owner/account?saved=Saved', 303);
    });
  };
