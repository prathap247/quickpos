import { after, before, describe, test } from 'node:test';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import type { FastifyInstance } from 'fastify';
import type pg from 'pg';
import { buildApp } from '../src/app.ts';
import { createPool } from '../src/db/pool.ts';
import { migrate } from '../src/db/migrate.ts';
import { createStore, revokeDevice } from '../src/auth/accounts.ts';
import { hashKey, newDeviceKey } from '../src/auth/crypto.ts';

// Needs a throwaway PostgreSQL: TEST_DATABASE_URL. Skipped when unset.
const url = process.env.TEST_DATABASE_URL;

describe('API against PostgreSQL', { skip: !url && 'TEST_DATABASE_URL not set' }, () => {
  let pool: pg.Pool;
  let app: FastifyInstance;
  const h = { authorization: '' };
  const other = { authorization: '' };
  let deviceId = '';

  async function connect(email: string, password: string, deviceName = 'Till 1') {
    return app.inject({ method: 'POST', url: '/v1/auth/register-device', payload: { email, password, deviceName } });
  }

  before(async () => {
    pool = createPool(url);
    await pool.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public');
    await migrate(pool);
    app = buildApp({ pool, logger: false });
    await createStore(pool, { storeId: 'store-test', storeName: 'Test Mart', ownerEmail: 'owner@test.example', ownerName: 'Olivia', password: 'correct horse 1' });
    await createStore(pool, { storeId: 'other', storeName: 'Other', ownerEmail: 'other@test.example', ownerName: 'Oscar', password: 'another pass 2' });
    let r = await connect('Owner@Test.example', 'correct horse 1');
    assert.equal(r.statusCode, 200, r.body);
    h.authorization = `Bearer ${r.json().deviceKey}`;
    deviceId = r.json().deviceId;
    assert.equal(r.json().storeName, 'Test Mart');
    r = await connect('other@test.example', 'another pass 2');
    other.authorization = `Bearer ${r.json().deviceKey}`;
  });
  after(async () => {
    await app?.close();
    await pool?.end();
  });

  const cola = { id: 'p-cola', name: 'Cola 1.25L', priceCents: 350, costCents: 160, barcodes: ['9300675024235'] };

  test('health', async () => {
    const r = await app.inject({ url: '/health' });
    assert.equal(r.statusCode, 200);
  });

  test('data needs a device key; a wrong or blocked key is refused', async () => {
    let r = await app.inject({ url: '/v1/products' });
    assert.equal(r.statusCode, 401);
    r = await app.inject({ url: '/v1/products', headers: { authorization: 'Bearer qpd_nope' } });
    assert.equal(r.statusCode, 401);
    r = await app.inject({ url: '/v1/products', headers: { 'x-store-id': 'store-test' } });
    assert.equal(r.statusCode, 401, 'the old store header no longer works');

    const extra = await connect('owner@test.example', 'correct horse 1', 'Till 2');
    const key = { authorization: `Bearer ${extra.json().deviceKey}` };
    assert.equal((await app.inject({ url: '/v1/products', headers: key })).statusCode, 200);
    assert.ok(await revokeDevice(pool, extra.json().deviceId));
    assert.equal((await app.inject({ url: '/v1/products', headers: key })).statusCode, 401);
    assert.equal((await app.inject({ url: '/v1/products', headers: h })).statusCode, 200, 'other tills keep working');
    const seen = (await pool.query('SELECT last_seen_at FROM devices WHERE id = $1', [deviceId])).rows[0];
    assert.ok(seen.last_seen_at);
  });

  test('wrong password is refused, then rate limited; keys are stored hashed', async () => {
    const r = await connect('owner@test.example', 'wrong');
    assert.equal(r.statusCode, 401);
    assert.equal((await connect('nobody@test.example', 'x')).statusCode, 401);
    for (let i = 0; i < 3; i++) await connect('owner@test.example', 'wrong');
    assert.equal((await connect('owner@test.example', 'correct horse 1')).statusCode, 429);
    const rows = (await pool.query('SELECT key_hash FROM devices')).rows;
    assert.ok(rows.every((d) => /^[0-9a-f]{64}$/.test(d.key_hash)));
  });

  test('rejects non-integer cents', async () => {
    const r = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [{ ...cola, priceCents: 3.5 }] } });
    assert.equal(r.statusCode, 400);
  });

  test('upsert, barcode lookup and changes-since pull', async () => {
    let r = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [cola] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ url: '/v1/products/barcode/9300675024235', headers: h });
    assert.equal(r.json().name, 'Cola 1.25L');
    assert.equal(r.json().priceCents, 350);

    r = await app.inject({ url: '/v1/products', headers: h });
    const { cursor, products } = r.json();
    assert.equal(products.length, 1);

    r = await app.inject({ url: `/v1/products?since=${encodeURIComponent(cursor)}`, headers: h });
    assert.equal(r.json().products.length, 0);

    await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [{ ...cola, priceCents: 399 }] } });
    r = await app.inject({ url: `/v1/products?since=${encodeURIComponent(cursor)}`, headers: h });
    assert.equal(r.json().products[0].priceCents, 399);
  });

  test('another store cannot see or overwrite products', async () => {
    let r = await app.inject({ url: '/v1/products/barcode/9300675024235', headers: other });
    assert.equal(r.statusCode, 404);
    r = await app.inject({ method: 'PUT', url: '/v1/products', headers: other, payload: { products: [cola] } });
    assert.equal(r.statusCode, 409);
  });

  test('sale sync is idempotent and totals are recomputed', async () => {
    const sale = {
      id: '0193c0de-0000-7000-8000-000000000001',
      registerId: 'reg-1',
      status: 'completed',
      createdAt: '2026-12-12T10:00:00+11:00',
      lines: [{ id: 'l1', productId: 'p-cola', name: 'Cola', quantity: 2, unitPriceCents: 352, shelfPriceCents: 399, costCents: 160, gstFree: false }],
      payments: [{ id: 'pay1', tender: 'cash', amountCents: 705 }],
      roundingCents: 1,
    };
    let r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sale] } });
    assert.deepEqual(r.json(), { accepted: [sale.id], duplicates: [] });
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sale] } });
    assert.deepEqual(r.json(), { accepted: [], duplicates: [sale.id] });

    const s = (await pool.query('SELECT total_cents, gst_cents FROM sales WHERE id = $1', [sale.id])).rows[0];
    assert.deepEqual(s, { total_cents: 704, gst_cents: 64 });
    const stock = (await pool.query(`SELECT sum(quantity)::int AS q FROM stock_movements WHERE product_id = 'p-cola'`)).rows[0];
    assert.equal(stock.q, -2);
  });

  test('split card and cash payments keep their card details', async () => {
    const sale = {
      id: '0193c0de-0000-7000-8000-000000000002',
      registerId: 'reg-1',
      status: 'completed',
      createdAt: '2026-12-12T11:00:00+11:00',
      lines: [{ id: 'l2', productId: 'p-cola', name: 'Cola', quantity: 1, unitPriceCents: 352, shelfPriceCents: 352, costCents: 160, gstFree: false }],
      payments: [
        { id: 'pay2', tender: 'cash', amountCents: 200 },
        { id: 'pay3', tender: 'card', amountCents: 152, reference: '445566', cardLabel: 'Visa', confirmedManually: true },
      ],
    };
    const r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sale] } });
    assert.equal(r.statusCode, 200, r.body);
    const rows = (await pool.query(
      'SELECT id, tender, in_drawer, card_label, moto, confirmed_manually FROM payments WHERE sale_id = $1 ORDER BY id', [sale.id])).rows;
    assert.deepEqual(rows, [
      { id: 'pay2', tender: 'cash', in_drawer: true, card_label: null, moto: false, confirmed_manually: false },
      { id: 'pay3', tender: 'card', in_drawer: false, card_label: 'Visa', moto: false, confirmed_manually: true },
    ]);
  });

  test('a refund puts stock back and links to the original sale', async () => {
    const refund = {
      id: '0193c0de-0000-7000-8000-000000000003',
      registerId: 'reg-1',
      status: 'refund',
      originalSaleId: '0193c0de-0000-7000-8000-000000000001',
      approvedBy: 'staff-alex',
      createdAt: '2026-12-12T12:00:00+11:00',
      lines: [{ id: 'l3', productId: 'p-cola', name: 'Cola', quantity: -1, unitPriceCents: 352, shelfPriceCents: 399, costCents: 160, gstFree: false, originalLineId: 'l1' }],
      payments: [{ id: 'pay4', tender: 'cash', amountCents: -350 }],
      roundingCents: 2,
    };
    const r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [refund] } });
    assert.equal(r.statusCode, 200, r.body);
    const s = (await pool.query('SELECT total_cents, gst_cents, original_sale_id, approved_by FROM sales WHERE id = $1', [refund.id])).rows[0];
    assert.deepEqual(s, { total_cents: -352, gst_cents: -32, original_sale_id: '0193c0de-0000-7000-8000-000000000001', approved_by: 'staff-alex' });
    const stock = (await pool.query(`SELECT quantity, reason FROM stock_movements WHERE ref_id = $1`, [refund.id])).rows;
    assert.deepEqual(stock, [{ quantity: 1, reason: 'refund' }]);
  });

  test('closed shifts sync idempotently (shared example)', async () => {
    const shift = JSON.parse(readFileSync(new URL('../../../packages/core-spec/sync-shift.example.json', import.meta.url), 'utf8'));
    for (let i = 0; i < 2; i++) {
      const r = await app.inject({ method: 'POST', url: '/v1/sync/shifts', headers: h, payload: { shifts: [shift] } });
      assert.equal(r.statusCode, 200, r.body);
    }
    const row = (await pool.query('SELECT staff_name, counted_cash_cents, expected_cash_cents, note FROM shifts WHERE id = $1', [shift.id])).rows[0];
    assert.deepEqual(row, { staff_name: 'Sam', counted_cash_cents: 34550, expected_cash_cents: 34560, note: '10c short' });
    const foreign = await app.inject({ method: 'POST', url: '/v1/sync/shifts', headers: other, payload: { shifts: [shift] } });
    assert.equal(foreign.statusCode, 409);
  });

  test('accepts the register\'s sale payload (shared example)', async () => {
    const sale = JSON.parse(readFileSync(new URL('../../../packages/core-spec/sync-sale.example.json', import.meta.url), 'utf8'));
    const r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sale] } });
    assert.equal(r.statusCode, 200, r.body);
    assert.deepEqual(r.json().accepted, [sale.id]);
    const s = (await pool.query('SELECT total_cents, gst_cents, rounding_cents FROM sales WHERE id = $1', [sale.id])).rows[0];
    assert.deepEqual(s, { total_cents: 1054, gst_cents: 64, rounding_cents: 1 });
  });

  test('stock moves sync idempotently and add up with sales into stock levels', async () => {
    const level = async (auth: { authorization: string }) => {
      const r = await app.inject({ url: '/v1/stock', headers: auth });
      assert.equal(r.statusCode, 200, r.body);
      return (r.json().levels as { productId: string; onHand: number }[]).find((l) => l.productId === 'p-cola')?.onHand ?? 0;
    };
    const before = await level(h);
    const moves = [
      { id: 'mv-1', productId: 'p-cola', quantity: 24, reason: 'receive', note: 'Coca-Cola Amatil', staffName: 'Sam', unitCostCents: 150, createdAt: '2026-12-12T08:00:00+11:00' },
      { id: 'mv-2', productId: 'p-cola', quantity: -1, reason: 'adjust', note: 'Damaged', staffName: 'Alex', createdAt: '2026-12-12T09:00:00+11:00' },
    ];
    let r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: h, payload: { moves } });
    assert.equal(r.statusCode, 200, r.body);
    assert.deepEqual(r.json(), { accepted: ['mv-1', 'mv-2'], duplicates: [] });
    r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: h, payload: { moves } });
    assert.deepEqual(r.json(), { accepted: [], duplicates: ['mv-1', 'mv-2'] });
    assert.equal(await level(h), before + 23);

    r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: h, payload: { moves: [{ ...moves[0], id: 'mv-3', productId: 'p-missing' }] } });
    assert.equal(r.statusCode, 400, 'unknown product refused');
    r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: h, payload: { moves: [{ ...moves[0], id: 'mv-4', quantity: 0 }] } });
    assert.equal(r.statusCode, 400, 'zero quantity refused');
    r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: other, payload: { moves: [{ ...moves[0], id: 'mv-5' }] } });
    assert.equal(r.statusCode, 400, 'another store cannot move this store\'s stock');
    assert.equal(await level(other), 0);
    r = await app.inject({ url: '/v1/stock' });
    assert.equal(r.statusCode, 401);
  });

  test('owner page: sign in, see only this store\'s day, block a till, sign out', async () => {
    const form = (o: Record<string, string>) => ({ 'content-type': 'application/x-www-form-urlencoded', payload: new URLSearchParams(o).toString() });
    let r = await app.inject({ url: '/owner' });
    assert.equal(r.statusCode, 200);
    assert.match(r.body, /owner sign-in/);
    assert.match(String(r.headers['content-security-policy']), /default-src 'none'/);

    let f = form({ email: 'owner@test.example', password: 'wrong password' });
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': f['content-type'] }, payload: f.payload });
    assert.equal(r.statusCode, 401);
    assert.match(r.body, /Email or password is wrong/);

    f = form({ email: 'owner@test.example', password: 'correct horse 1' });
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': f['content-type'], origin: 'https://evil.example' }, payload: f.payload });
    assert.equal(r.statusCode, 403, 'a post from another site is refused');
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': f['content-type'], origin: 'null', 'sec-fetch-site': 'cross-site' }, payload: f.payload });
    assert.equal(r.statusCode, 403, 'a hidden-origin post from another site is refused');

    r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': f['content-type'], origin: 'null', 'sec-fetch-site': 'same-origin' }, payload: f.payload });
    assert.equal(r.statusCode, 303);
    const setCookie = String(r.headers['set-cookie']);
    assert.match(setCookie, /HttpOnly/);
    assert.match(setCookie, /SameSite=Strict/);
    const cookie = setCookie.split(';')[0]!;
    const stored = (await pool.query('SELECT token_hash FROM owner_sessions')).rows;
    assert.ok(stored.every((s) => /^[0-9a-f]{64}$/.test(s.token_hash) && !cookie.includes(s.token_hash)));

    // A name that would be HTML is shown as text.
    const sneaky = {
      id: '0193c0de-0000-7000-8000-0000000000aa', registerId: 'reg-1', status: 'completed', createdAt: '2026-12-12T11:00:00+11:00',
      lines: [{ id: 'lx', productId: 'p-cola', name: '<script>x</script>', quantity: 1, unitPriceCents: 100, shelfPriceCents: 100, costCents: 50, gstFree: true }],
      payments: [{ id: 'payx', tender: 'card', amountCents: 100 }], roundingCents: 0,
    };
    await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sneaky] } });
    await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: other, payload: { sales: [{ ...sneaky, id: '0193c0de-0000-7000-8000-0000000000bb', lines: [{ ...sneaky.lines[0], id: 'ly', name: 'Other store item' }], payments: [{ id: 'payy', tender: 'cash', amountCents: 100 }] }] } });

    r = await app.inject({ url: '/owner?date=2026-12-12', headers: { cookie } });
    assert.equal(r.statusCode, 200);
    assert.match(r.body, /Test Mart/);
    assert.match(r.body, /Cola/);
    assert.match(r.body, /\$7\.04/);
    assert.match(r.body, /Till 1/);
    assert.ok(r.body.includes('&#60;script&#62;x&#60;/script&#62;'));
    assert.ok(!r.body.includes('<script>'));
    assert.ok(!r.body.includes('Other store item'), 'another store\'s sales never show');
    r = await app.inject({ url: '/owner?date=2026-12-11', headers: { cookie } });
    assert.match(r.body, /No sales synced for this day/);

    const otherDevice = (await pool.query(`SELECT id FROM devices WHERE store_id = 'other' LIMIT 1`)).rows[0].id;
    await app.inject({ method: 'POST', url: `/owner/devices/${otherDevice}/block`, headers: { cookie } });
    assert.equal((await pool.query('SELECT revoked_at FROM devices WHERE id = $1', [otherDevice])).rows[0].revoked_at, null, 'cannot block another store\'s till');

    // (Logins for this owner are rate limited by an earlier test, so add the till directly.)
    const freshKey = newDeviceKey();
    const freshId = 'dev_to_block';
    await pool.query(`INSERT INTO devices (id, store_id, name, key_hash) VALUES ($1, 'store-test', 'Till to block', $2)`, [freshId, hashKey(freshKey)]);
    await app.inject({ method: 'POST', url: `/owner/devices/${freshId}/block`, headers: { cookie, origin: 'https://evil.example' } });
    assert.equal((await pool.query('SELECT revoked_at FROM devices WHERE id = $1', [freshId])).rows[0].revoked_at, null, 'cross-site block refused');
    r = await app.inject({ method: 'POST', url: `/owner/devices/${freshId}/block`, headers: { cookie } });
    assert.equal(r.statusCode, 303);
    r = await app.inject({ url: '/v1/products', headers: { authorization: `Bearer ${freshKey}` } });
    assert.equal(r.statusCode, 401, 'a blocked till stops syncing');

    r = await app.inject({ url: '/owner/stock', headers: { cookie } });
    assert.equal(r.statusCode, 200);
    assert.match(r.body, /Stock on hand/);
    assert.match(r.body, /Cola 1\.25L/);
    assert.match(r.body, /Damaged/);
    // Low stock: cola has 23 + earlier moves; give it its own alert level above that.
    r = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [{ ...cola, reorderAt: 1000 }] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [{ ...cola }] } });
    assert.equal((await pool.query(`SELECT reorder_at FROM products WHERE id = 'p-cola'`)).rows[0].reorder_at, 1000, 'an older till that omits it keeps it');
    r = await app.inject({ url: '/v1/products', headers: h });
    assert.equal(r.json().products.find((p: { id: string }) => p.id === 'p-cola').reorderAt, 1000);
    r = await app.inject({ url: '/owner/stock?show=low', headers: { cookie } });
    assert.match(r.body, /Running low/);
    assert.match(r.body, /Cola 1\.25L/);
    assert.match(r.body, /tag low/);
    r = await app.inject({ url: '/owner/stock?show=out', headers: { cookie } });
    assert.match(r.body, /<h2>Out of stock/);
    assert.doesNotMatch(r.body, /tag low/, 'running-low products are not listed as out');

    const lf = new URLSearchParams({ lowStockDefault: '12' }).toString();
    r = await app.inject({ method: 'POST', url: '/owner/settings/low-stock', headers: { cookie, 'content-type': 'application/x-www-form-urlencoded', origin: 'https://evil.example' }, payload: lf });
    assert.equal((await pool.query(`SELECT low_stock_default FROM stores WHERE id = 'store-test'`)).rows[0].low_stock_default, 5, 'cross-site change refused');
    r = await app.inject({ method: 'POST', url: '/owner/settings/low-stock', headers: { cookie, 'content-type': 'application/x-www-form-urlencoded' }, payload: lf });
    assert.equal(r.headers.location, '/owner/stock?saved=1');
    assert.equal((await pool.query(`SELECT low_stock_default FROM stores WHERE id = 'store-test'`)).rows[0].low_stock_default, 12);
    r = await app.inject({ url: '/v1/stock', headers: h });
    assert.equal(r.json().lowStockDefault, 12);
    r = await app.inject({ url: '/v1/stock', headers: other });
    assert.equal(r.json().lowStockDefault, 5, 'only this store changed');

    r = await app.inject({ url: '/owner/stock?q=zzz%25', headers: { cookie } });
    assert.match(r.body, /No products yet/);
    r = await app.inject({ url: '/owner/stock' });
    assert.equal(r.statusCode, 303, 'stock page needs sign-in');

    r = await app.inject({ method: 'POST', url: '/owner/logout', headers: { cookie } });
    assert.equal(r.statusCode, 303);
    r = await app.inject({ url: '/owner', headers: { cookie } });
    assert.match(r.body, /owner sign-in/, 'signed out session no longer works');
  });
});
