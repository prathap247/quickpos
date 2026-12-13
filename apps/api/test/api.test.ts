import { after, before, describe, test } from 'node:test';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import type { FastifyInstance } from 'fastify';
import type pg from 'pg';
import { buildApp } from '../src/app.ts';
import { createPool } from '../src/db/pool.ts';
import { migrate } from '../src/db/migrate.ts';
import { createStore, revokeDevice } from '../src/auth/accounts.ts';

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
});
