import { after, before, describe, test } from 'node:test';
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';
import type { FastifyInstance } from 'fastify';
import type pg from 'pg';
import { buildApp } from '../src/app.ts';
import { createPool, inTransaction } from '../src/db/pool.ts';
import { migrate } from '../src/db/migrate.ts';
import { changeEmail, createStore, revokeDevice, setPassword } from '../src/auth/accounts.ts';
import { hashKey, newDeviceKey } from '../src/auth/crypto.ts';
import { MemoryMailer } from '../src/alerts/email.ts';
import { runDueAlerts } from '../src/alerts/low-stock.ts';
import { draftDueOrders } from '../src/alerts/auto-orders.ts';
import { answerQuestion, runAskTool, type AskModel } from '../src/owner/ask.ts';
import type { BetaMessage } from '@anthropic-ai/sdk/resources/beta/messages/messages';

// Needs a throwaway PostgreSQL: TEST_DATABASE_URL. Skipped when unset.
const url = process.env.TEST_DATABASE_URL;

describe('API against PostgreSQL', { skip: !url && 'TEST_DATABASE_URL not set' }, () => {
  let pool: pg.Pool;
  let app: FastifyInstance;
  const h = { authorization: '' };
  const other = { authorization: '' };
  let deviceId = '';
  const mailer = new MemoryMailer('Test');

  async function connect(email: string, password: string, deviceName = 'Till 1') {
    return app.inject({ method: 'POST', url: '/v1/auth/register-device', payload: { email, password, deviceName } });
  }

  before(async () => {
    pool = createPool(url);
    await pool.query('DROP SCHEMA public CASCADE; CREATE SCHEMA public');
    await migrate(pool);
    app = buildApp({ pool, logger: false, mailer, publicUrl: 'https://pos.example' });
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

  test('the bare address goes to the owner site', async () => {
    const r = await app.inject({ url: '/' });
    assert.equal(r.statusCode, 302);
    assert.equal(r.headers.location, '/owner');
  });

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

  test('a sale the database cannot store is refused with 400 (the till parks it), not a 500 retried forever', async () => {
    const bad = {
      id: 'bad-qty-1', registerId: 'reg-1', status: 'completed', createdAt: new Date().toISOString(),
      lines: [{ id: 'bad-l1', productId: 'p-cola', name: 'Cola', quantity: 3_000_000_000, unitPriceCents: 1, shelfPriceCents: 1, costCents: 1, gstFree: false }],
      payments: [],
    };
    const r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [bad] } });
    assert.equal(r.statusCode, 400, r.body);
    assert.doesNotMatch(r.body, /integer|out of range|sale_lines/, 'no database details');
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM sales WHERE id = 'bad-qty-1'`)).rows[0].n, 0, 'rolled back');
    const health = await app.inject({ url: '/health' });
    assert.deepEqual(health.json(), { ok: true });
  });

  test('a bill from another till can be looked up by number for a return', async () => {
    const sale = {
      id: 'look-1', registerId: 'reg-a', status: 'completed', number: 41, createdAt: new Date().toISOString(),
      lines: [
        { id: 'look-l1', productId: 'p-cola', name: 'Cola', quantity: 3, unitPriceCents: 300, shelfPriceCents: 300, costCents: 100, gstFree: false },
        { id: 'look-l2', productId: 'p-milk', name: 'Milk', quantity: 1, unitPriceCents: 350, shelfPriceCents: 350, costCents: 200, gstFree: true },
      ],
      payments: [{ id: 'look-p1', tender: 'card', amountCents: 1250, cardLabel: 'Visa' }],
    };
    const refund = {
      id: 'look-r1', registerId: 'reg-b', status: 'refund', number: 3, createdAt: new Date().toISOString(), originalSaleId: 'look-1',
      lines: [{ id: 'look-rl1', productId: 'p-cola', name: 'Cola', quantity: -1, unitPriceCents: 300, shelfPriceCents: 300, costCents: 100, gstFree: false, originalLineId: 'look-l1' }],
      payments: [{ id: 'look-rp1', tender: 'cash', amountCents: -300 }],
    };
    let r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sale, refund] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ url: '/v1/sales/lookup?number=41', headers: h });
    assert.equal(r.statusCode, 200, r.body);
    const [found] = r.json().sales;
    assert.equal(r.json().sales.length, 1);
    assert.equal(found.id, 'look-1');
    assert.equal(found.registerId, 'reg-a');
    assert.equal(found.totalCents, 1250);
    assert.deepEqual(found.lines.map((l: { id: string; quantity: number }) => [l.id, l.quantity]), [['look-l1', 3], ['look-l2', 1]]);
    assert.equal(found.payments[0].cardLabel, 'Visa');
    assert.deepEqual(found.returned, { 'look-l1': 1 });
    r = await app.inject({ url: '/v1/sales/lookup?number=41&excludeRegister=reg-b', headers: h });
    assert.deepEqual(r.json().sales[0].returned, {}, 'the asking till counts its own refunds');
    assert.equal((await app.inject({ url: '/v1/sales/lookup?number=3', headers: h })).json().sales.length, 0, 'refunds are not offered');
    assert.equal((await app.inject({ url: '/v1/sales/lookup?number=41', headers: other })).json().sales.length, 0, 'another store sees nothing');
    assert.equal((await app.inject({ url: '/v1/sales/lookup', headers: h })).statusCode, 400);
    assert.equal((await app.inject({ url: '/v1/sales/lookup?number=41' })).statusCode, 401);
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
    assert.match(String(r.headers['content-security-policy']), /font-src 'self'/);
    const font = await app.inject({ url: '/owner/fonts/fraunces-latin-600-normal.woff2' });
    assert.equal(font.statusCode, 200);
    assert.equal(font.headers['content-type'], 'font/woff2');
    assert.match(String(font.headers['cache-control']), /immutable/);
    assert.equal((await app.inject({ url: '/owner/fonts/..%2F..%2Fpackage.json' })).statusCode, 404);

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
    assert.match(r.body, /No products match/);
    r = await app.inject({ url: '/owner/stock' });
    assert.equal(r.statusCode, 303, 'stock page needs sign-in');

    r = await app.inject({ method: 'POST', url: '/owner/logout', headers: { cookie } });
    assert.equal(r.statusCode, 303);
    r = await app.inject({ url: '/owner', headers: { cookie } });
    assert.match(r.body, /owner sign-in/, 'signed out session no longer works');
  });

  test('members, offers and settlements from tills', async () => {
    const milk = { id: 'p-milk', name: 'Milk 2L', priceCents: 350, costCents: 260, gstFree: true, barcodes: ['9300633603000'], ageRestricted: false };
    const beer = { id: 'p-beer', name: 'Lager 6pk', priceCents: 2499, costCents: 1700, barcodes: ['9300830006375'], ageRestricted: true };
    let r = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [milk, beer] } });
    assert.equal(r.statusCode, 200, r.body);
    await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [{ ...beer, ageRestricted: undefined }] } });
    assert.equal((await pool.query(`SELECT age_restricted FROM products WHERE id = 'p-beer'`)).rows[0].age_restricted, true, 'kept when a till leaves it out');

    r = await app.inject({ method: 'PUT', url: '/v1/members', headers: h, payload: { members: [{ id: 'm-1', name: 'Priya', phone: '0412 345 678', cardCode: 'M1', discountBp: 500 }] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ method: 'PUT', url: '/v1/members', headers: h, payload: { members: [{ id: 'm-9', name: 'Greedy', discountBp: 9000 }] } });
    assert.equal(r.statusCode, 400, 'member discount is at most 50%');
    r = await app.inject({ method: 'PUT', url: '/v1/members', headers: h, payload: { members: [{ id: 'm-2', name: 'Copy', cardCode: 'M1' }] } });
    assert.equal(r.statusCode, 400, 'a member card is used once');
    r = await app.inject({ method: 'PUT', url: '/v1/members', headers: other, payload: { members: [{ id: 'm-1', name: 'Hijack' }] } });
    assert.equal(r.statusCode, 400, 'another store cannot overwrite a member');
    r = await app.inject({ url: '/v1/members', headers: h });
    assert.deepEqual(r.json().members.map((m: { name: string; discountBp: number }) => [m.name, m.discountBp]), [['Priya', 500]]);
    const cursor = r.json().cursor;
    r = await app.inject({ url: `/v1/members?since=${encodeURIComponent(cursor)}`, headers: h });
    assert.equal(r.json().members.length, 0);
    assert.equal((await app.inject({ url: '/v1/members', headers: other })).json().members.length, 0);

    // Below cost is raised to cost: 260 GST-free.
    r = await app.inject({ method: 'PUT', url: '/v1/offers', headers: h, payload: { offers: [{ id: 'o-1', productId: 'p-milk', priceCents: 100, label: 'Near expiry', endsAt: '2099-01-01T00:00:00Z' }] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ url: '/v1/offers', headers: h });
    assert.equal(r.json().offers[0].priceCents, 260);
    assert.equal(r.json().offers[0].showOnReceipt, false, 'offer names stay off receipts unless asked');
    r = await app.inject({ method: 'PUT', url: '/v1/offers', headers: h, payload: { offers: [{ id: 'o-2', productId: 'p-beer', priceCents: 2200, label: '', showOnReceipt: true }] } });
    assert.equal(r.statusCode, 200, 'an offer name is optional: ' + r.body);
    assert.deepEqual((await pool.query(`SELECT label, show_on_receipt FROM offers WHERE id = 'o-2'`)).rows[0], { label: '', show_on_receipt: true });
    r = await app.inject({ method: 'PUT', url: '/v1/offers', headers: other, payload: { offers: [{ id: 'o-x', productId: 'p-milk', priceCents: 100, label: 'x' }] } });
    assert.equal(r.statusCode, 400, 'offer on another store\'s product refused');

    const sale = {
      id: '0193c0de-0000-7000-8000-0000000000m1', registerId: 'reg-1', status: 'completed', createdAt: '2026-12-19T11:00:00+11:00',
      memberId: 'm-1', ageVerified: true, number: 42,
      lines: [
        { id: 'lm1', productId: 'p-milk', name: 'Milk 2L', quantity: 1, unitPriceCents: 260, shelfPriceCents: 350, costCents: 260, gstFree: true, priceNote: 'Near expiry' },
        { id: 'lm2', productId: 'p-beer', name: 'Lager 6pk', quantity: 1, unitPriceCents: 2499, shelfPriceCents: 2499, costCents: 1700, gstFree: false },
      ],
      payments: [{ id: 'pm1', tender: 'card', amountCents: 2759 }],
    };
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sale] } });
    assert.equal(r.statusCode, 200, r.body);
    const saved = (await pool.query(`SELECT member_id, age_verified, bill_number FROM sales WHERE id = $1`, [sale.id])).rows[0];
    assert.deepEqual(saved, { member_id: 'm-1', age_verified: true, bill_number: 42 });
    assert.equal((await pool.query(`SELECT price_note FROM sale_lines WHERE id = 'lm1'`)).rows[0].price_note, 'Near expiry');

    const settlement = {
      id: 'st-1', registerId: 'reg-1', tradingDay: '2026-12-19', salesCents: 2759, byTender: { card: 2759 }, floatCents: 20000,
      expectedCashCents: 20000, countedCashCents: 19950, cardSystemCents: 2759, cardTerminalCents: 2759, createdAt: '2026-12-19T21:00:00+11:00',
      from: 'ignored extra field',
    };
    for (let i = 0; i < 2; i++) {
      r = await app.inject({ method: 'POST', url: '/v1/sync/settlements', headers: h, payload: { settlements: [settlement] } });
      assert.equal(r.statusCode, 200, r.body);
    }
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM settlements`)).rows[0].n, 1, 'idempotent');
  });

  test('owner back office: products, offers, members, reports, orders', async () => {
    const formHeaders = (cookie: string) => ({ cookie, 'content-type': 'application/x-www-form-urlencoded' });
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    let r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': 'application/x-www-form-urlencoded' }, payload: enc({ email: 'owner@test.example', password: 'correct horse 1' }) });
    assert.equal(r.statusCode, 303, r.body);
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    const post = (url: string, o: Record<string, string>) => app.inject({ method: 'POST', url, headers: formHeaders(cookie), payload: enc(o) });

    r = await app.inject({ url: '/owner/products', headers: { cookie } });
    assert.match(r.body, /Milk 2L/);
    assert.match(r.body, /18\+/);
    assert.equal((await app.inject({ url: '/owner/products' })).statusCode, 303, 'needs sign-in');

    // New product below cost needs the tick.
    const p = { name: 'Bread', category: 'Bakery', barcodes: '9310055536000', price: '2.00', cost: '2.50', gstFree: '1', active: '1' };
    r = await post('/owner/products', p);
    assert.match(r.body, /below cost/);
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM products WHERE name = 'Bread'`)).rows[0].n, 0);
    r = await post('/owner/products', { ...p, belowCost: '1' });
    assert.equal(r.statusCode, 303);
    const bread = (await pool.query(`SELECT * FROM products WHERE name = 'Bread'`)).rows[0];
    assert.deepEqual([bread.store_id, Number(bread.price_cents), Number(bread.cost_cents), bread.gst_free], ['store-test', 200, 250, true]);
    r = await post('/owner/products', { name: 'Copy', barcodes: '9310055536000', price: '3', cost: '1', active: '1' });
    assert.match(r.body, /already used by Bread/);
    r = await app.inject({ method: 'POST', url: '/owner/products', headers: { ...formHeaders(cookie), origin: 'https://evil.example' }, payload: enc({ ...p, name: 'Evil', belowCost: '1' }) });
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM products WHERE name = 'Evil'`)).rows[0].n, 0, 'cross-site save refused');
    // Edit keeps the id; the till pulls the change.
    r = await post('/owner/products', { id: bread.id, name: 'White Bread', barcodes: '9310055536000', price: '4.00', cost: '2.50', memberPrice: '3.50', gstFree: '1', active: '1' });
    assert.equal(r.statusCode, 303, r.body);
    r = await app.inject({ url: '/v1/products', headers: h });
    const pulled = r.json().products.find((x: { id: string }) => x.id === bread.id);
    assert.deepEqual([pulled.name, pulled.priceCents, pulled.memberPriceCents], ['White Bread', 400, 350]);

    r = await post('/owner/offers', { product: '9310055536000', price: '1.00', label: 'Member special', membersOnly: '1', ends: '2099-01-01' });
    assert.equal(r.statusCode, 303, r.body);
    assert.match(decodeURIComponent(String(r.headers.location)), /sells at \$2\.50/);
    r = await app.inject({ url: '/owner/offers', headers: { cookie } });
    assert.match(r.body, /White Bread/);
    r = await post('/owner/offers', { product: 'Nothing like this', price: '1.00', label: 'x' });
    assert.match(r.body, /No product with that name/);

    r = await post('/owner/members', { name: 'Tom', phone: '0400 111 222', cardCode: 'M2', discount: '7.5' });
    assert.equal(r.statusCode, 303);
    assert.equal((await pool.query(`SELECT discount_bp FROM members WHERE name = 'Tom'`)).rows[0].discount_bp, 750);
    // The same Add member form sent twice saves one member.
    const mfid = '21111111-2222-4333-8444-555555555555';
    r = await post('/owner/members', { name: 'Ann', email: 'ann@test.example', fid: mfid });
    assert.equal(r.statusCode, 303);
    r = await post('/owner/members', { name: 'Ann', email: 'ann@test.example', fid: mfid });
    assert.equal(r.statusCode, 303);
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM members WHERE name = 'Ann'`)).rows[0].n, 1);
    r = await post('/owner/members', { name: 'Ann B', email: 'ANN@test.example' });
    assert.match(r.body, /already has this email/);
    r = await post('/owner/members', { name: 'Too much', discount: '60' });
    assert.match(r.body, /0 to 50/);
    r = await post('/owner/members/m-1/discount', { discount: '10' });
    assert.match(decodeURIComponent(String(r.headers.location)), /Priya now gets 10% off/);
    assert.equal((await pool.query(`SELECT discount_bp FROM members WHERE id = 'm-1'`)).rows[0].discount_bp, 1000);
    r = await post('/owner/members', { name: 'Tom again', phone: '0400111222' });
    assert.match(r.body, /already has this phone/);
    r = await app.inject({ url: '/owner/members?q=0412', headers: { cookie } });
    assert.match(r.body, /Priya/);
    assert.doesNotMatch(r.body, /<td>Tom/);

    r = await app.inject({ url: '/owner/reports?by=product&from=2026-12-19&to=2026-12-19', headers: { cookie } });
    assert.match(r.body, /Lager 6pk/);
    assert.match(r.body, /\$27\.59/);
    r = await app.inject({ url: '/owner/reports?by=category&from=2026-12-19&to=2026-12-19&download=1', headers: { cookie } });
    assert.match(String(r.headers['content-type']), /text\/csv/);
    assert.match(r.body, /^Category,Quantity/);
    r = await app.inject({ url: '/owner/reports?by=gst&from=2026-12-19&to=2026-12-19', headers: { cookie } });
    assert.match(r.body, /G3 GST-free sales/);
    assert.match(r.body, /\$2\.60/);
    assert.match(r.body, /\$2\.27/, '1A: GST in the beer');
    r = await app.inject({ url: '/owner/reports?by=hour&from=2026-12-19&to=2026-12-19', headers: { cookie } });
    assert.match(r.body, /11:00/);

    r = await app.inject({ url: '/owner?date=2026-12-19', headers: { cookie } });
    assert.match(r.body, /End of day/);
    assert.match(r.body, /<th>Bill<\/th>/);
    assert.match(r.body, /<b>000042<\/b>/, 'the bill number printed on the receipt');
    assert.match(r.body, /-\$0\.50/);

    // Supplier and a suggested order from what is running low (store default 12).
    r = await post('/owner/suppliers', { name: 'Dairy Co', phone: '02 9000 1111' });
    assert.equal(r.statusCode, 303);
    r = await post('/owner/suppliers', { name: 'dairy co ' });
    assert.match(r.body, /already a supplier called/);
    const supplier = (await pool.query(`SELECT id FROM suppliers WHERE name = 'Dairy Co'`)).rows[0].id;
    // A double click sends the same form twice: one order, not two.
    const fid = '11111111-2222-4333-8444-555555555555';
    r = await post('/owner/orders', { supplierId: supplier, suggest: '1', fid });
    assert.equal(r.statusCode, 303);
    const resent = await post('/owner/orders', { supplierId: supplier, suggest: '1', fid });
    assert.equal(resent.headers.location, r.headers.location);
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM purchase_orders WHERE supplier_id = $1`, [supplier])).rows[0].n, 1);
    const orderUrl = String(r.headers.location);
    const orderId = orderUrl.split('/').pop()!;
    r = await app.inject({ url: orderUrl, headers: { cookie } });
    assert.match(r.body, /Purchase order 1/);
    assert.match(r.body, /Milk 2L/, 'milk is below the alert level');
    r = await post(`${orderUrl}/lines`, { product: '9300830006375', quantity: '2', cost: '17.50' });
    assert.equal(r.statusCode, 303);
    r = await post(`${orderUrl}/ordered`, {});
    const beerLine = (await pool.query(`SELECT l.id FROM purchase_order_lines l WHERE l.order_id = $1 AND l.product_id = 'p-beer'`, [orderId])).rows[0].id;
    const before = Number((await pool.query(`SELECT coalesce(sum(quantity), 0) AS n FROM stock_movements WHERE product_id = 'p-beer'`)).rows[0].n);
    r = await post(`${orderUrl}/receive`, { [`q_${beerLine}`]: '1', [`c_${beerLine}`]: '18.00' });
    assert.equal(r.statusCode, 303);
    const after = Number((await pool.query(`SELECT coalesce(sum(quantity), 0) AS n FROM stock_movements WHERE product_id = 'p-beer'`)).rows[0].n);
    assert.equal(after - before, 1, 'the short delivery is what was received');
    assert.equal(Number((await pool.query(`SELECT cost_cents FROM products WHERE id = 'p-beer'`)).rows[0].cost_cents), 1800);
    r = await post(`${orderUrl}/receive`, {});
    const again = Number((await pool.query(`SELECT coalesce(sum(quantity), 0) AS n FROM stock_movements WHERE product_id = 'p-beer'`)).rows[0].n);
    assert.equal(again, after, 'received once only');

    // Another store's owner cannot see the order.
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': 'application/x-www-form-urlencoded' }, payload: enc({ email: 'other@test.example', password: 'another pass 2' }) });
    const otherCookie = String(r.headers['set-cookie']).split(';')[0]!;
    r = await app.inject({ url: orderUrl, headers: { cookie: otherCookie } });
    assert.equal(r.statusCode, 303);
    r = await app.inject({ url: '/owner/members', headers: { cookie: otherCookie } });
    assert.doesNotMatch(r.body, /Priya/);
  });

  test('owner changes email and password; operator reset', async () => {
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    const ct = { 'content-type': 'application/x-www-form-urlencoded' };
    const login = (email: string, password: string) =>
      app.inject({ method: 'POST', url: '/owner/login', headers: ct, payload: enc({ email, password }) });
    let r = await login('other@test.example', 'another pass 2');
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    const save = (o: Record<string, string>) => app.inject({ method: 'POST', url: '/owner/account', headers: { ...ct, cookie }, payload: enc(o) });
    r = await save({ email: 'other@test.example', current: 'wrong', password: 'new password 3', confirm: 'new password 3' });
    assert.match(r.body, /Current password is wrong/);
    r = await save({ email: 'owner@test.example', current: 'another pass 2' });
    assert.match(r.body, /Another account uses that email/);
    r = await save({ email: 'oscar@test.example', current: 'another pass 2', password: 'short', confirm: 'short' });
    assert.match(r.body, /at least 10/);
    r = await save({ email: 'oscar@test.example', current: 'another pass 2', password: 'new password 3', confirm: 'new password 3' });
    assert.equal(r.statusCode, 303);
    r = await app.inject({ url: '/owner', headers: { cookie } });
    assert.match(r.body, /owner sign-in/, 'a password change signs the page out');
    assert.equal((await login('other@test.example', 'another pass 2')).statusCode, 401);
    assert.equal((await login('oscar@test.example', 'new password 3')).statusCode, 303);
    assert.equal((await app.inject({ url: '/v1/products', headers: other })).statusCode, 200, 'tills stay connected');

    assert.equal(await setPassword(pool, 'OSCAR@test.example', 'operator reset 4'), true);
    assert.equal(await setPassword(pool, 'nobody@test.example', 'operator reset 4'), false);
    await assert.rejects(setPassword(pool, 'oscar@test.example', 'short'));
    assert.equal((await login('oscar@test.example', 'operator reset 4')).statusCode, 303);
    assert.equal(await changeEmail(pool, 'oscar@test.example', 'not an email'), 'invalid');
    assert.equal(await changeEmail(pool, 'oscar@test.example', 'o@test.example'), 'ok');
  });
  test('weighed items, cartons, multi-buy deals, cost changes, labels and accounting export', async () => {
    let r = await app.inject({
      method: 'PUT', url: '/v1/products', headers: h,
      payload: { products: [
        { id: 'p-banana', name: 'Bananas', priceCents: 399, costCents: 200, soldByWeight: true, barcodes: ['00123'] },
        { id: 'p-beer', name: 'Lager 375ml', priceCents: 400, costCents: 180, barcodes: ['9300000000019'], ageRestricted: true },
        { id: 'p-beer24', name: 'Lager carton 24', priceCents: 6500, costCents: 4320, packOf: 'p-beer', packUnits: 24, barcodes: ['9300000000026'] },
        { id: 'p-self', name: 'Loop', priceCents: 100, costCents: 50, packOf: 'p-self', packUnits: 2 },
      ] },
    });
    assert.equal(r.statusCode, 200, r.body);
    const pulled = (await app.inject({ url: '/v1/products', headers: h })).json().products as Record<string, unknown>[];
    const by = (id: string) => pulled.find((x) => x.id === id)!;
    assert.deepEqual([by('p-banana').soldByWeight, by('p-beer24').packOf, by('p-beer24').packUnits], [true, 'p-beer', 24]);
    assert.equal(by('p-self').packOf, null, 'a pack of itself is dropped');

    // 0.452 kg of bananas and a carton: stock moves grams and singles.
    await pool.query(`INSERT INTO stock_movements (store_id, product_id, quantity, reason) VALUES ('store-test', 'p-beer', 48, 'receive'), ('store-test', 'p-banana', 5000, 'receive')`);
    r = await app.inject({
      method: 'POST', url: '/v1/sync/sales', headers: h,
      payload: { sales: [{
        id: 's-weigh', registerId: 'r1', status: 'completed', createdAt: '2026-12-15T10:00:00+11:00', ageVerified: true,
        lines: [
          { id: 'l-w1', productId: 'p-banana', name: 'Bananas', quantity: 1, unitPriceCents: 180, shelfPriceCents: 180, costCents: 90, gstFree: true, weightGrams: 452, stockQuantity: 452 },
          { id: 'l-w2', productId: 'p-beer24', name: 'Lager carton 24', quantity: 1, unitPriceCents: 6500, shelfPriceCents: 6500, costCents: 4320, gstFree: false, stockProductId: 'p-beer', stockQuantity: 24 },
        ],
        payments: [{ id: 'pay-w', tender: 'card', amountCents: 6680 }],
      }] },
    });
    assert.equal(r.statusCode, 200, r.body);
    const levels = Object.fromEntries((await app.inject({ url: '/v1/stock', headers: h })).json().levels.map((l: { productId: string; onHand: number }) => [l.productId, l.onHand]));
    assert.equal(levels['p-banana'], 5000 - 452);
    assert.equal(levels['p-beer'], 48 - 24);
    assert.equal(levels['p-beer24'], undefined, 'packs have no stock of their own');
    const line = (await pool.query(`SELECT weight_grams FROM sale_lines WHERE id = 'l-w1'`)).rows[0];
    assert.equal(line.weight_grams, 452);

    // Multi-buy from a till: floored at the cheapest set's cost.
    r = await app.inject({
      method: 'PUT', url: '/v1/offers', headers: h,
      payload: { offers: [{ id: 'o-2for', productId: 'p-beer', productIds: ['p-beer', 'p-cola'], buyQuantity: 2, priceCents: 100, label: '2 for $1' }] },
    });
    assert.equal(r.statusCode, 200, r.body);
    const deal = (await app.inject({ url: '/v1/offers', headers: h })).json().offers.find((x: { id: string }) => x.id === 'o-2for');
    assert.deepEqual([deal.buyQuantity, [...deal.productIds].sort(), deal.priceCents], [2, ['p-beer', 'p-cola'], 2 * 176]);

    // Owner page.
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': 'application/x-www-form-urlencoded' }, payload: enc({ email: 'owner@test.example', password: 'correct horse 1' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    const post = (url: string, o: Record<string, string>) =>
      app.inject({ method: 'POST', url, headers: { cookie, 'content-type': 'application/x-www-form-urlencoded' }, payload: enc(o) });

    r = await post('/owner/offers/multibuy', { buy: '6', price: '20.00', label: 'Any 6 for $20', products: 'Lager 375ml\n9300675024235' });
    assert.equal(r.statusCode, 303, r.body);
    r = await post('/owner/offers/multibuy', { buy: '2', price: '5', products: 'No such thing' });
    assert.match(r.body, /Nothing found for &#34;No such thing&#34;/);
    r = await app.inject({ url: '/owner/offers', headers: { cookie } });
    assert.match(r.body, /6 for \$20.00/);

    r = await post('/owner/products', { name: 'Lager carton 6', packOf: 'Lager 375ml', packUnits: '6', price: '20', cost: '10.80', active: '1' });
    assert.equal(r.statusCode, 303, r.body);
    assert.equal((await pool.query(`SELECT pack_units FROM products WHERE name = 'Lager carton 6'`)).rows[0].pack_units, 6);
    r = await post('/owner/products', { name: 'Bad pack', packOf: 'Nope', packUnits: '6', price: '20', cost: '10', active: '1' });
    assert.match(r.body, /No single product/);

    // A cost rise shows with a price that keeps the old margin.
    r = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [{ id: 'p-beer', name: 'Lager 375ml', priceCents: 400, costCents: 200, barcodes: ['9300000000019'] }] } });
    assert.equal(r.statusCode, 200);
    r = await app.inject({ url: '/owner/products/costs', headers: { cookie } });
    assert.match(r.body, /Lager 375ml/);
    assert.match(r.body, /\$1.80 → \$2.00/);
    assert.match(r.body, /Use \$4.49/, 'keeps 50.5% margin: 2.00 / (1 - .505) * 1.1 = 4.44, ends in 9');

    // The Today page lists it under Needs your attention, with a link to fix it.
    r = await app.inject({ url: '/owner/today', headers: { cookie } });
    assert.match(r.body, /Needs your attention/);
    assert.match(r.body, /href="\/owner\/products\/costs">1 cost rise waiting for a new price/);

    // One tap sets the suggested price (worked out on the server, not taken from the form).
    const lager = (await pool.query(`SELECT id FROM products WHERE name = 'Lager 375ml' AND store_id = 'store-1'`)).rows[0]?.id
      ?? (await pool.query(`SELECT id FROM products WHERE name = 'Lager 375ml'`)).rows[0].id;
    r = await post('/owner/products/costs/apply', { ids: lager, days: '30', price: '0.01' });
    assert.equal(r.statusCode, 303);
    assert.equal(Number((await pool.query(`SELECT price_cents FROM products WHERE id = $1`, [lager])).rows[0].price_cents), 449);
    r = await app.inject({ url: '/owner/products/costs', headers: { cookie } });
    assert.doesNotMatch(r.body, /Use \$4.49/, 'nothing left to update');
    r = await app.inject({ url: '/owner/today', headers: { cookie } });
    assert.doesNotMatch(r.body, /cost rise waiting/);

    r = await app.inject({ url: '/owner/labels?changed=0&q=Lager', headers: { cookie } });
    assert.match(r.body, /class="label"/);
    assert.match(r.body, /<svg class="bc"/);
    assert.match(r.body, /Pack of 24/);

    r = await app.inject({ url: '/owner/accounting?from=2026-12-15&to=2026-12-15&download=xero', headers: { cookie } });
    assert.equal(r.statusCode, 200);
    assert.match(String(r.headers['content-type']), /text\/csv/);
    const rows = r.body.trim().split('\r\n').slice(1).map((x) => x.split(','));
    assert.ok(rows.length >= 3, r.body);
    assert.equal(rows.reduce((a, x) => a + Math.round(Number(x[5]) * 100), 0), 591, 'balances once Xero adds 10% GST to the 59.09 of sales');
    r = await post('/owner/accounting', { sales: '41000', card: '1-1210' });
    assert.equal(r.statusCode, 303);
    r = await app.inject({ url: '/owner/accounting?from=2026-12-15&to=2026-12-15&download=journal', headers: { cookie } });
    assert.match(r.body, /41000,Sales,,\d/);
    assert.match(r.body, /1-1210,Card takings/);
  });

  test('owner stock dashboard: receive, adjust, count, alert level, archive, CSV and the daily low stock email', async () => {
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    await createStore(pool, { storeId: 'shop3', storeName: 'Corner Store', ownerEmail: 'corner@test.example', ownerName: 'Cara', password: 'corner pass 5' });
    const key3 = newDeviceKey();
    await pool.query(`INSERT INTO devices (id, store_id, name, key_hash) VALUES ('dev3', 'shop3', 'Till', $1)`, [hashKey(key3)]);
    const other = { authorization: `Bearer ${key3}` };
    let r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': 'application/x-www-form-urlencoded' }, payload: enc({ email: 'corner@test.example', password: 'corner pass 5' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    const post = (url: string, o: Record<string, string>, extra: Record<string, string> = {}) =>
      app.inject({ method: 'POST', url, headers: { cookie, 'content-type': 'application/x-www-form-urlencoded', ...extra }, payload: enc(o) });
    const onHand = async (id: string) => Number((await pool.query(`SELECT coalesce(sum(quantity), 0) AS q FROM stock_movements WHERE product_id = $1`, [id])).rows[0].q);

    r = await app.inject({
      method: 'PUT', url: '/v1/products', headers: other,
      payload: { products: [
        { id: 'x-milk', name: 'Milk 2L', category: 'Dairy', priceCents: 450, costCents: 300, barcodes: ['9300000000101'] },
        { id: 'x-bread', name: 'Bread', category: 'Bakery', priceCents: 400, costCents: 200, barcodes: [] },
        { id: 'x-milk6', name: 'Milk 2L crate', priceCents: 2400, costCents: 1700, barcodes: [], packOf: 'x-milk', packUnits: 6 },
      ] },
    });
    assert.equal(r.statusCode, 200, r.body);
    // 28 milk sold in the last 4 weeks = 1 a day.
    await pool.query(`INSERT INTO stock_movements (store_id, product_id, quantity, reason, created_at) VALUES ('shop3', 'x-milk', 40, 'receive', now() - interval '20 days'), ('shop3', 'x-milk', -28, 'sale', now() - interval '2 days')`);

    r = await app.inject({ url: '/owner/stock', headers: { cookie } });
    assert.equal(r.statusCode, 200);
    assert.match(r.body, /Milk 2L<\/a>/);
    assert.doesNotMatch(r.body, /Milk 2L crate/, 'packs have no stock of their own');
    assert.match(r.body, /Bread<\/a>.*?tag refund/s, 'bread is out');
    assert.match(r.body, /12 days/, '12 milk at 1 a day');
    assert.match(r.body, /<b>12<\/b><span>Total units on hand/);
    assert.match(r.body, /All-time sales/);

    // Receive with a new cost; adjust; count.
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'receive', quantity: '10', cost: '3.20', note: 'Inv 55' }, { origin: 'https://evil.example' });
    assert.equal(await onHand('x-milk'), 12, 'cross-site post refused');
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'receive', quantity: '10', cost: '3.20', note: 'Inv 55' });
    assert.match(String(r.headers.location), /msg=received/);
    assert.equal(await onHand('x-milk'), 22);
    const milk = (await pool.query(`SELECT cost_cents, previous_cost_cents, updated_at FROM products WHERE id = 'x-milk'`)).rows[0];
    assert.deepEqual([Number(milk.cost_cents), Number(milk.previous_cost_cents)], [320, 300]);
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'adjust', quantity: '-2', reason: 'Damaged', note: 'dropped' });
    assert.equal(await onHand('x-milk'), 20);
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'adjust', quantity: '0', reason: 'Damaged' });
    assert.match(String(r.headers.location), /msg=zero/);
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'count', quantity: '17' });
    assert.match(String(r.headers.location), /msg=counted/);
    assert.equal(await onHand('x-milk'), 17);
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'count', quantity: '17' });
    assert.match(String(r.headers.location), /msg=same/);
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'receive', quantity: 'lots' });
    assert.match(String(r.headers.location), /msg=qty/);
    r = await post('/owner/stock/item', { id: 'p-cola', action: 'receive', quantity: '5' });
    assert.equal(r.headers.location, '/owner/stock', 'another store\'s product is not found');

    // Tills see the owner's changes at their next sync.
    const levels = Object.fromEntries((await app.inject({ url: '/v1/stock', headers: other })).json().levels.map((l: { productId: string; onHand: number }) => [l.productId, l.onHand]));
    assert.equal(levels['x-milk'], 17);

    r = await app.inject({ url: '/owner/stock/item?id=x-milk', headers: { cookie } });
    assert.match(r.body, /Damaged: dropped/);
    assert.match(r.body, /Cara \(owner page\)/);
    assert.match(r.body, /Counted 17/);
    r = await app.inject({ url: '/owner/stock/item?id=x-milk6', headers: { cookie } });
    assert.equal(r.headers.location, '/owner/stock/item?id=x-milk', 'a pack opens its single');

    // Own alert level makes milk low; suggested order covers 2 weeks + level.
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'alert', alertAt: '20' });
    assert.equal((await pool.query(`SELECT reorder_at FROM products WHERE id = 'x-milk'`)).rows[0].reorder_at, 20);
    r = await app.inject({ url: '/owner/stock.csv?show=low', headers: { cookie } });
    assert.match(String(r.headers['content-type']), /text\/csv/);
    assert.match(r.body, /^Milk 2L,Dairy,,each,17,20,28,17,23,3.20,54.40,Low\r$/m, 'order: max(14 + 20, 2 x 20) - 17 = 23');
    r = await app.inject({ url: '/owner/stock?q=9300000000101', headers: { cookie } });
    assert.match(r.body, /Milk 2L<\/a>/, 'search by barcode');
    assert.doesNotMatch(r.body, /Bread<\/a>/);

    // Email settings.
    r = await post('/owner/stock/alerts', { emails: 'not an email', hour: '7' });
    assert.match(String(r.headers.location), /msg=emails/);
    r = await post('/owner/stock/alerts', { emails: 'Boss@Shop.example, manager@shop.example', hour: '7' });
    assert.match(String(r.headers.location), /msg=saved/);
    assert.deepEqual((await pool.query(`SELECT alert_emails FROM stores WHERE id = 'shop3'`)).rows[0].alert_emails, ['boss@shop.example', 'manager@shop.example']);
    r = await post('/owner/stock/alerts/test', {});
    assert.match(String(r.headers.location), /msg=test/);
    assert.equal(mailer.sent.length, 1);
    const sent = mailer.sent[0]!;
    assert.deepEqual(sent.to, ['boss@shop.example', 'manager@shop.example']);
    assert.match(sent.subject, /^Corner Store: 1 out of stock, 1 running low(, \d+ things? to check)? \(test\)$/);
    assert.match(sent.text, /^Corner Store: good morning\n\nYesterday \(/);
    assert.match(sent.text, /Milk 2L: 17 on hand, alert at 20, runs out 17 days, order 23/);
    assert.match(sent.text, /Bread \(OUT\)/);
    assert.match(sent.html, /https:\/\/pos\.example\/owner\/stock\?show=low/);

    // Daily run: 6am Sydney is before the 7am setting; 7:05 sends once; a second run that day does not.
    mailer.sent.length = 0;
    await pool.query(`UPDATE stores SET alert_last_sent_on = NULL, timezone = 'Australia/Sydney' WHERE id = 'shop3'`);
    assert.deepEqual(await runDueAlerts(pool, mailer, undefined, new Date('2026-12-20T06:00:00+11:00')), []);
    assert.deepEqual(await runDueAlerts(pool, mailer, undefined, new Date('2026-12-20T07:05:00+11:00')), ['shop3']);
    assert.deepEqual(await runDueAlerts(pool, mailer, undefined, new Date('2026-12-20T09:00:00+11:00')), []);
    assert.equal(mailer.sent.length, 1);
    assert.deepEqual(await runDueAlerts(pool, mailer, undefined, new Date('2026-12-21T07:00:00+11:00')), ['shop3'], 'next day');
    r = await app.inject({ url: '/owner/stock', headers: { cookie } });
    assert.match(r.body, /Last emails/);
    assert.match(r.body, /Test sent/);

    // Archive takes it (and its packs) off the tills; restore brings them back.
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'archive' });
    assert.match(String(r.headers.location), /msg=archived/);
    assert.deepEqual((await pool.query(`SELECT id FROM products WHERE store_id = 'shop3' AND NOT active ORDER BY id`)).rows.map((x) => x.id), ['x-milk', 'x-milk6']);
    r = await app.inject({ url: '/owner/stock', headers: { cookie } });
    assert.doesNotMatch(r.body, /id=x-milk">Change/);
    r = await app.inject({ url: '/owner/stock?show=archived', headers: { cookie } });
    assert.match(r.body, /id=x-milk">Change/);
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'receive', quantity: '5' });
    assert.equal(await onHand('x-milk'), 17, 'no stock changes while archived');
    r = await post('/owner/stock/item', { id: 'x-milk', action: 'restore' });
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM products WHERE store_id = 'shop3' AND NOT active`)).rows[0].n, 0);

    // Turning the email off.
    r = await post('/owner/stock/alerts', { emails: '', hour: '7' });
    assert.deepEqual((await pool.query(`SELECT alert_emails FROM stores WHERE id = 'shop3'`)).rows[0].alert_emails, []);
    assert.deepEqual(await runDueAlerts(pool, mailer, undefined, new Date('2026-12-22T08:00:00+11:00')), []);
  });
  test('owner Today page: live totals, tills right now, last week; no cashier speed', async () => {
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    await createStore(pool, { storeId: 'shop4', storeName: 'Live Mart', ownerEmail: 'live@test.example', ownerName: 'Lee', password: 'live pass 66' });
    await pool.query(`UPDATE stores SET timezone = 'Australia/Sydney' WHERE id = 'shop4'`);
    const key4 = newDeviceKey();
    await pool.query(`INSERT INTO devices (id, store_id, name, key_hash) VALUES ('dev4', 'shop4', 'Front till', $1)`, [hashKey(key4)]);
    const till = { authorization: `Bearer ${key4}` };
    let r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': 'application/x-www-form-urlencoded' }, payload: enc({ email: 'live@test.example', password: 'live pass 66' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;

    const ago = (min: number) => new Date(Date.now() - min * 60_000).toISOString();
    let n = 0;
    const bill = (staff: [string, string] | null, at: string, seconds: number | null, cents: number, qty = 1) => ({
      id: `live-${++n}`, registerId: 'reg-live', status: 'completed', createdAt: at,
      ...(staff ? { staffId: staff[0], staffName: staff[1] } : {}),
      ...(seconds != null ? { startedAt: new Date(new Date(at).getTime() - seconds * 1000).toISOString() } : {}),
      lines: [{ id: `ll-${n}`, productId: 'x', name: 'Thing', quantity: qty, unitPriceCents: cents, shelfPriceCents: cents, costCents: 1, gstFree: false }],
      payments: [{ id: `lp-${n}`, tender: 'cash', amountCents: cents * qty }],
    });
    const sam: [string, string] = ['s-sam', 'Sam'];
    const ann: [string, string] = ['s-ann', 'Ann'];
    const sales = [
      bill(sam, ago(3), 40, 500, 2),
      bill(sam, ago(4), 60, 300),
      bill(sam, ago(5), 50, 200),
      bill(sam, ago(6), 3600, 100), // left open an hour: not counted in speed
      bill(ann, ago(2), 90, 1000),
      bill(ann, ago(7), 120, 1000),
      bill(null, ago(8), null, 700), // an older till: no cashier
      bill(sam, ago(7 * 24 * 60 + 5), 30, 2000), // same time last week
    ];
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: till, payload: { sales } });
    assert.equal(r.statusCode, 200, r.body);
    const row = (await pool.query(`SELECT staff_name, device_id, started_at IS NOT NULL AS timed FROM sales WHERE id = 'live-1'`)).rows[0];
    assert.deepEqual(row, { staff_name: 'Sam', device_id: 'dev4', timed: true });

    assert.equal((await app.inject({ url: '/owner/today' })).statusCode, 303, 'signed out goes to sign-in');
    r = await app.inject({ url: '/owner/today', headers: { cookie } });
    assert.equal(r.statusCode, 200);
    const html = r.body;
    assert.match(html, /http-equiv="refresh" content="60"/);
    assert.match(html, /aria-current="page">Today</);
    // Today: 1000 + 300 + 200 + 100 + 1000 + 1000 + 700 = $43.00 from 7 customers; last week $20.00.
    assert.match(html, /\$43\.00 <small class="ok">▲ 115%<\/small><\/b><span>Sales so far/);
    assert.match(html, /<b>7 <small class="ok">▲ 600%<\/small><\/b><span>Customers/);
    assert.match(html, /\$6\.14<\/b><span>Average bill/);
    assert.match(html, /<b>Front till<\/b><\/td>\s*<td>Ann<\/td>/, 'till shows its name and the latest cashier');
    assert.match(html, /tag live">Serving/);
    assert.doesNotMatch(html, /Cashier speed|Fastest/, 'cashier speed was removed (owner no longer needs it)');

    // End of day $5 short on the front till shows under Needs your attention.
    await pool.query(
      `INSERT INTO settlements (id, store_id, register_id, trading_day, sales_cents, by_tender, float_cents, expected_cash_cents,
                                counted_cash_cents, card_system_cents, card_terminal_cents, created_at)
       VALUES ('st-live', 'shop4', 'reg-live', (now() AT TIME ZONE 'Australia/Sydney')::date, 4300, '{}', 0, 4300, 3800, 0, 0, now())`,
    );
    r = await app.inject({ url: '/owner/today', headers: { cookie } });
    assert.match(r.body, /Needs your attention/);
    assert.match(r.body, /<li class="bad"><a href="\/owner\?date=[\d-]+">Front till: cash short \$5\.00 at end of day<\/a>/);

    r = await app.inject({ url: '/owner/today?period=7', headers: { cookie } });
    assert.equal(r.statusCode, 200, 'old links with a period still open');
    // Another store's owner sees none of it.
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': 'application/x-www-form-urlencoded' }, payload: enc({ email: 'corner@test.example', password: 'corner pass 5' }) });
    r = await app.inject({ url: '/owner/today', headers: { cookie: String(r.headers['set-cookie']).split(';')[0]! } });
    assert.doesNotMatch(r.body, /Front till/);
  });

  test('a mangled sign-in cookie shows the sign-in page, not a server error', async () => {
    const r = await app.inject({ url: '/owner', headers: { cookie: 'qp_owner=%E0%A4%A' } });
    assert.equal(r.statusCode, 200);
    assert.match(r.body, /password/i);
  });

  test('a transaction that fails is rolled back and its connection is not reused half-done', async () => {
    await pool.query('CREATE TABLE IF NOT EXISTS tx_probe (id text PRIMARY KEY)');
    await assert.rejects(
      inTransaction(pool, async (c) => {
        await c.query(`INSERT INTO tx_probe VALUES ('a')`);
        await c.query('SELECT 1/0');
      }),
      /division by zero/,
    );
    // A refused save (returns an error message) rolls back too.
    const err = await inTransaction(pool, async (c) => {
      await c.query(`INSERT INTO tx_probe VALUES ('b')`);
      return 'refused';
    }, (e) => !e);
    assert.equal(err, 'refused');
    assert.equal((await pool.query('SELECT count(*)::int AS n FROM tx_probe')).rows[0].n, 0);
    // Every pooled connection still works (none is stuck in an aborted transaction).
    await Promise.all(Array.from({ length: 10 }, () => pool.query('SELECT 1')));
    await pool.query('DROP TABLE tx_probe');
  });

  test('low stock emails: one store failing does not stop the others', async () => {
    await pool.query(`UPDATE stores SET alert_emails = '{}'`);
    await pool.query(`UPDATE stores SET alert_emails = '{boss@test.example}', alert_hour = 0, alert_last_sent_on = NULL, timezone = 'Australia/Sydney' WHERE id IN ('store-test', 'other')`);
    await pool.query(`INSERT INTO products (id, store_id, name, price_cents, cost_cents, reorder_at) VALUES ('p-low-a', 'store-test', 'Low A', 100, 50, 5), ('p-low-b', 'other', 'Low B', 100, 50, 5) ON CONFLICT (id) DO NOTHING`);
    // A pool that fails every query about store "other" except the failure log.
    const flaky = new Proxy(pool, {
      get(target, prop) {
        if (prop !== 'query') return Reflect.get(target, prop);
        return (text: string, params?: unknown[]) => {
          if (Array.isArray(params) && params[0] === 'other' && !/alert_log/.test(text)) return Promise.reject(new Error('connection reset'));
          return target.query(text, params);
        };
      },
    });
    const box = new MemoryMailer('Test');
    const sent = await runDueAlerts(flaky, box, undefined, new Date('2026-12-22T09:00:00+11:00'));
    assert.deepEqual(sent, ['store-test']);
    assert.equal(box.sent.length, 1);
    const log = (await pool.query(`SELECT status, error FROM alert_log WHERE store_id = 'other' ORDER BY id DESC LIMIT 1`)).rows[0];
    assert.equal(log.status, 'failed');
    assert.match(log.error, /connection reset/);
    await pool.query(`UPDATE stores SET alert_emails = '{}' WHERE id IN ('store-test', 'other')`);
  });

  test('a big weighed delivery (over a tonne in grams) is accepted', async () => {
    const put = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [{ id: 'p-flour', name: 'Flour bulk', priceCents: 300, costCents: 100, soldByWeight: true }] } });
    assert.equal(put.statusCode, 200, put.body);
    const r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: h, payload: { moves: [{ id: 'mv-flour', productId: 'p-flour', quantity: 2_000_000, reason: 'receive', createdAt: '2026-12-20T09:00:00+11:00' }] } });
    assert.equal(r.statusCode, 200, r.body);
    assert.deepEqual(r.json().accepted, ['mv-flour']);
  });
  test('cash out, gift cards, ID check and the receipt link', async () => {
    const at = '2026-12-20T10:00:00+11:00';
    // Sell a $50 gift card, paid by card with $20 cash out.
    const sell = {
      id: 'gc-sale-1', registerId: 'reg-1', status: 'completed', createdAt: at, ageVerified: true, ageCheck: 'id', receiptKey: 'abcdefgh23456789',
      lines: [{ id: 'gc-l1', productId: 'gift-card', name: 'Gift card ****9012', quantity: 1, unitPriceCents: 5000, shelfPriceCents: 5000,
        costCents: 0, gstFree: true, giftCardCode: '123456789012', stockQuantity: 0 }],
      payments: [
        { id: 'gc-p1', tender: 'card', amountCents: 7000 },
        { id: 'gc-p2', tender: 'cash', amountCents: -2000, cashOut: true },
      ],
      roundingCents: 0,
    };
    let r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [sell] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ url: '/v1/giftcards/123456789012', headers: h });
    assert.deepEqual(r.json(), { code: '123456789012', exists: true, balanceCents: 5000 });
    r = await app.inject({ url: '/v1/giftcards/123456789012', headers: other });
    assert.equal(r.json().exists, false, 'another store cannot see the card');

    // Spend $35.20 of it.
    const spend = {
      id: 'gc-sale-2', registerId: 'reg-1', status: 'completed', createdAt: at,
      lines: [{ id: 'gc-l2', productId: 'p-cola', name: 'Cola', quantity: 1, unitPriceCents: 3520, shelfPriceCents: 3520, costCents: 160, gstFree: false }],
      payments: [{ id: 'gc-p3', tender: 'giftcard', amountCents: 3520, reference: '123456789012' }],
      roundingCents: 0,
    };
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [spend] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ url: '/v1/giftcards/123456789012', headers: h });
    assert.equal(r.json().balanceCents, 1480);

    const row = (await pool.query(`SELECT age_check, receipt_key FROM sales WHERE id = 'gc-sale-1'`)).rows[0];
    assert.deepEqual(row, { age_check: 'id', receipt_key: 'abcdefgh23456789' });

    // The customer's receipt page needs the right key.
    r = await app.inject({ url: '/r/gc-sale-1.abcdefgh23456789' });
    assert.equal(r.statusCode, 200);
    assert.match(r.body, /Cash out/);
    assert.match(r.body, /\$70\.00/);
    r = await app.inject({ url: '/r/gc-sale-1.wrongwrongwrong1' });
    assert.equal(r.statusCode, 404);
    r = await app.inject({ url: '/r/gc-sale-2.abcdefgh23456789' });
    assert.equal(r.statusCode, 404, 'a sale without a key has no public page');

    // Refused 18+ sales are kept for the licence records, once.
    const refusal = { id: 'ref-1', registerId: 'reg-1', item: 'Victoria Bitter 30 pack', staffName: 'Sam', createdAt: at };
    r = await app.inject({ method: 'POST', url: '/v1/sync/refusals', headers: h, payload: { refusals: [refusal, refusal] } });
    assert.equal(r.statusCode, 200, r.body);
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM age_refusals WHERE store_id = 'store-test'`)).rows[0].n, 1);
  });

  test('till settings from the owner site, and receiving an emailed order at the till', async () => {
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    const ct = { 'content-type': 'application/x-www-form-urlencoded' };
    let r = await app.inject({ method: 'POST', url: '/owner/login', headers: ct, payload: enc({ email: 'owner@test.example', password: 'correct horse 1' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    const post = (url: string, o: Record<string, string>) => app.inject({ method: 'POST', url, headers: { ...ct, cookie }, payload: enc(o) });

    r = await app.inject({ url: '/v1/store/till-settings', headers: h });
    assert.deepEqual(r.json(), { settings: null, updatedAt: null });
    r = await post('/owner/tills', {
      name: 'Test Mart', abn: '51 824 753 556', address: '1 Main St', phone: '', footer: 'Thanks!',
      printReceipts: 'always', drawerOpenOn: 'pay', autoLockMinutes: '10', cashOutMaxCents: '50000', scaleLabel: 'price',
    });
    assert.equal(r.statusCode, 303, r.body);
    r = await app.inject({ url: '/v1/store/till-settings', headers: h });
    const ts = r.json();
    assert.ok(ts.updatedAt);
    assert.equal(ts.settings.printReceipts, 'always');
    assert.equal(ts.settings.cashOutMaxCents, 50000);
    assert.equal(ts.settings.phone, null);

    // An order emailed to the supplier, then scanned in at the till.
    r = await post('/owner/suppliers', { name: 'Drinks Direct', email: 'orders@drinks.example' });
    assert.equal(r.statusCode, 303, r.body);
    const supplier = (await pool.query(`SELECT id FROM suppliers WHERE name = 'Drinks Direct'`)).rows[0].id;
    r = await post('/owner/orders', { supplierId: supplier, fid: '22222222-2222-4333-8444-555555555555' });
    const orderUrl = String(r.headers.location);
    const orderId = orderUrl.split('/').pop()!;
    await post(`${orderUrl}/lines`, { product: '9300675024235', quantity: '24', cost: '1.60' });
    const sentBefore = mailer.sent.length;
    r = await post(`${orderUrl}/email`, {});
    assert.equal(r.statusCode, 303, r.body);
    assert.equal(mailer.sent.length, sentBefore + 1);
    assert.deepEqual(mailer.sent.at(-1)!.to, ['orders@drinks.example']);
    assert.match(mailer.sent.at(-1)!.text, /Cola/);

    r = await app.inject({ url: '/v1/orders/open', headers: h });
    const order = r.json().orders.find((o: { id: unknown }) => String(o.id) === orderId);
    assert.ok(order, 'the emailed order is waiting at the till');
    assert.deepEqual(order.lines[0].barcodes, ['9300675024235']);
    r = await app.inject({ url: '/v1/orders/open', headers: other });
    assert.equal(r.json().orders.length, 0, 'another store does not see it');

    const stock = async () => Number((await pool.query(`SELECT coalesce(sum(quantity), 0) AS n FROM stock_movements WHERE product_id = 'p-cola'`)).rows[0].n);
    const before = await stock();
    const receive = { lines: [{ lineId: order.lines[0].lineId, quantity: 20 }], staffName: 'Sam' };
    r = await app.inject({ method: 'POST', url: `/v1/orders/${orderId}/receive`, headers: h, payload: receive });
    assert.equal(r.statusCode, 200, r.body);
    assert.equal((await stock()) - before, 20);
    r = await app.inject({ method: 'POST', url: `/v1/orders/${orderId}/receive`, headers: h, payload: receive });
    assert.equal(r.statusCode, 409, 'received once only');
    assert.equal((await stock()) - before, 20);
  });

  test('owner Ask: off without a key; with one, answers from the store\'s own figures', async () => {
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    let r = await app.inject({ method: 'POST', url: '/owner/login', headers: { 'content-type': 'application/x-www-form-urlencoded' }, payload: enc({ email: 'owner@test.example', password: 'correct horse 1' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    r = await app.inject({ url: '/owner/ask', headers: { cookie } });
    assert.match(r.body, /Ask is not switched on/);

    // A fake model: first asks for the sales summary, then answers with it.
    const seen: unknown[] = [];
    const ask: AskModel = async (req) => {
      seen.push(req);
      const last = req.messages.at(-1)!;
      if (typeof last.content === 'string') {
        return { id: 'm1', type: 'message', role: 'assistant', model: req.model, stop_reason: 'tool_use', stop_sequence: null,
          content: [{ type: 'tool_use', id: 'tu1', name: 'sales_summary', input: { from: '2026-12-20', to: '2026-12-20' } }],
          usage: { input_tokens: 1, output_tokens: 1 } } as unknown as BetaMessage;
      }
      const result = (last.content as { type: string; content: string }[])[0]!;
      return { id: 'm2', type: 'message', role: 'assistant', model: req.model, stop_reason: 'end_turn', stop_sequence: null,
        content: [{ type: 'text', text: `Figures: ${result.content}` }], usage: { input_tokens: 1, output_tokens: 1 } } as unknown as BetaMessage;
    };
    const answer = await answerQuestion(pool, ask, { storeId: 'store-test', storeName: 'Test Mart', tz: 'Australia/Sydney' }, 'How much today?');
    assert.match(answer, /"bills":\d+/);
    assert.match(answer, /cash out given/);
    const first = seen[0] as { model: string; tools: { name: string }[]; fallbacks: string };
    assert.equal(first.model, 'claude-opus-5-5');
    assert.equal(first.fallbacks, 'default');
    assert.deepEqual(first.tools.map((t) => t.name), ['sales_summary', 'sales_breakdown', 'stock', 'staff_and_shifts']);

    // Tools stay in the store and reject bad input.
    const otherStore = JSON.parse(await runAskTool(pool, 'other', 'Australia/Sydney', 'sales_summary', { from: '2026-12-20', to: '2026-12-20' }));
    assert.equal(otherStore.bills, 0);
    await assert.rejects(runAskTool(pool, 'store-test', 'Australia/Sydney', 'sales_summary', { from: "x'; DROP TABLE sales;--", to: '2026-12-20' }));
    const best = JSON.parse(await runAskTool(pool, 'store-test', 'Australia/Sydney', 'sales_breakdown', { from: '2026-12-01', to: '2026-12-31', by: 'product', order: 'most', limit: 5 }));
    assert.ok(best.length > 0);
  });
  test('owner removes a member (hidden from tills, history kept) and can undo', async () => {
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    const ct = { 'content-type': 'application/x-www-form-urlencoded' };
    let r = await app.inject({ method: 'POST', url: '/owner/login', headers: ct, payload: enc({ email: 'owner@test.example', password: 'correct horse 1' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    const post = (url: string, o: Record<string, string> = {}) => app.inject({ method: 'POST', url, headers: { ...ct, cookie }, payload: enc(o) });
    r = await post('/owner/members', { name: 'Gone Soon', phone: '0499 111 222', fid: '33333333-2222-4333-8444-555555555555' });
    assert.equal(r.statusCode, 303, r.body);
    const id = '33333333-2222-4333-8444-555555555555';
    r = await post(`/owner/members/${id}/remove`);
    assert.equal(r.statusCode, 200);
    assert.match(r.body, /Removed Gone Soon/);
    assert.doesNotMatch(r.body.split('Removed Gone Soon')[1]!, /Gone Soon/, 'no longer listed');
    r = await app.inject({ url: '/v1/members', headers: h });
    const m = r.json().members.find((x: { id: string }) => x.id === id);
    assert.equal(m?.active, false, 'tills get the removal');
    r = await post(`/owner/members/${id}/restore`);
    assert.equal(r.statusCode, 303);
    assert.equal((await pool.query('SELECT active FROM members WHERE id = $1', [id])).rows[0].active, true);
    r = await post('/owner/members/nope/remove');
    assert.match(r.body, /not found/);
  });
  test('pay later, bill note and discount, drawer opened with no sale', async () => {
    const at = '2026-12-20T11:00:00+11:00';
    let r = await app.inject({ method: 'PUT', url: '/v1/members', headers: h, payload: { members: [{ id: 'mem-tab', name: 'Ravi Tab', phone: '0400 555 666' }] } });
    assert.equal(r.statusCode, 200, r.body);
    const line = (id: string, cents: number) => ({ id, productId: 'p-cola', name: 'Cola', quantity: 1, unitPriceCents: cents, shelfPriceCents: 400, costCents: 160, gstFree: false });
    const onTab = {
      id: 'tab-1', registerId: 'reg-1', status: 'completed', createdAt: at, memberId: 'mem-tab', note: 'Deliver Friday', discountCents: 40,
      lines: [line('tab-l1', 360), line('tab-l2', 360)], payments: [{ id: 'tab-p1', tender: 'account', amountCents: 720 }], roundingCents: 0,
    };
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [onTab] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ url: '/v1/members/mem-tab/account', headers: h });
    assert.deepEqual(r.json(), { memberId: 'mem-tab', owedCents: 720 });
    // Paying $5 off: a bill with no lines.
    const payOff = {
      id: 'tab-2', registerId: 'reg-1', status: 'completed', createdAt: at, memberId: 'mem-tab', lines: [],
      payments: [{ id: 'tab-p2', tender: 'cash', amountCents: 500 }, { id: 'tab-p3', tender: 'account', amountCents: -500 }], roundingCents: 0,
    };
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [payOff] } });
    assert.equal(r.statusCode, 200, r.body);
    r = await app.inject({ url: '/v1/members/mem-tab/account', headers: h });
    assert.equal(r.json().owedCents, 220);
    r = await app.inject({ url: '/v1/members/mem-tab/account', headers: other });
    assert.equal(r.json().owedCents, 0, 'another store sees nothing');
    // No lines and no pay later is refused; pay later needs a member.
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [{ ...payOff, id: 'tab-3', payments: [{ id: 'tab-p4', tender: 'cash', amountCents: 0 }] }] } });
    assert.equal(r.statusCode, 400);
    r = await app.inject({ method: 'POST', url: '/v1/sync/sales', headers: h, payload: { sales: [{ ...onTab, id: 'tab-4', memberId: null, lines: [line('tab-l9', 100)], payments: [{ id: 'tab-p9', tender: 'account', amountCents: 100 }] }] } });
    assert.equal(r.statusCode, 400);
    const row = (await pool.query(`SELECT note, discount_cents::int AS d FROM sales WHERE id = 'tab-1'`)).rows[0];
    assert.deepEqual(row, { note: 'Deliver Friday', d: 40 });

    const open = { id: 'dr-1', registerId: 'reg-1', reason: 'Change for the till', staffName: 'Sam', createdAt: at };
    r = await app.inject({ method: 'POST', url: '/v1/sync/drawer-opens', headers: h, payload: { opens: [open, open] } });
    assert.equal(r.statusCode, 200, r.body);
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM drawer_opens WHERE store_id = 'store-test'`)).rows[0].n, 1);

    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    const ct = { 'content-type': 'application/x-www-form-urlencoded' };
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: ct, payload: enc({ email: 'owner@test.example', password: 'correct horse 1' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    r = await app.inject({ url: '/owner/cards', headers: { cookie } });
    assert.match(r.body, /Ravi Tab/);
    assert.match(r.body, /\$2\.20/);
    assert.match(r.body, /Change for the till/);
  });

  test('best-before batches: oldest first, mark down, thrown out; auto-drafted supplier orders', async () => {
    const enc = (o: Record<string, string>) => new URLSearchParams(o).toString();
    const ct = { 'content-type': 'application/x-www-form-urlencoded' };
    let r = await app.inject({ method: 'POST', url: '/owner/login', headers: ct, payload: enc({ email: 'owner@test.example', password: 'correct horse 1' }) });
    const cookie = String(r.headers['set-cookie']).split(';')[0]!;
    const post = (url: string, o: Record<string, string>) => app.inject({ method: 'POST', url, headers: { ...ct, cookie }, payload: enc(o) });
    const get = (url: string) => app.inject({ url, headers: { cookie } });
    const day = async (n: number) =>
      (await pool.query<{ d: string }>(`SELECT to_char((now() AT TIME ZONE 'Australia/Sydney')::date + $1::int, 'YYYY-MM-DD') AS d`, [n])).rows[0]!.d;
    const yog = { id: 'p-yog', name: 'Greek Yoghurt 1kg', priceCents: 600, costCents: 300, barcodes: ['9300000000111'] };
    const milk = { id: 'p-milk2', name: 'Farm Milk 2L', priceCents: 450, costCents: 250, barcodes: ['9300000000222'] };
    const cheese = { id: 'p-cheese', name: 'Tasty Cheese 500g', priceCents: 800, costCents: 400, barcodes: ['9300000000333'] };
    r = await app.inject({ method: 'PUT', url: '/v1/products', headers: h, payload: { products: [yog, milk, cheese] } });
    assert.equal(r.statusCode, 200, r.body);

    // Two deliveries of yoghurt with their own dates, then 5 go: the older batch goes first.
    const at = new Date().toISOString();
    const moves = [
      { id: 'bb-1', productId: 'p-yog', quantity: 10, reason: 'receive', expiresOn: await day(1), createdAt: at },
      { id: 'bb-2', productId: 'p-yog', quantity: 10, reason: 'receive', expiresOn: await day(3), createdAt: at },
      { id: 'bb-3', productId: 'p-yog', quantity: -5, reason: 'adjust', note: 'Sold', createdAt: at },
      { id: 'bb-4', productId: 'p-milk2', quantity: 6, reason: 'receive', expiresOn: await day(-1), createdAt: at },
      // A date on a take-away move is ignored.
      { id: 'bb-5', productId: 'p-milk2', quantity: -1, reason: 'adjust', expiresOn: await day(9), createdAt: at },
    ];
    r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: h, payload: { moves } });
    assert.equal(r.statusCode, 200, r.body);
    assert.equal((await pool.query(`SELECT count(*)::int AS n FROM stock_movements WHERE client_id = 'bb-5' AND expires_on IS NULL`)).rows[0].n, 1);
    r = await app.inject({ method: 'POST', url: '/v1/sync/stock', headers: h, payload: { moves: [{ ...moves[0], id: 'bb-x', expiresOn: '2027-02-30' }] } });
    assert.equal(r.statusCode, 400, 'not a real date');

    r = await get('/owner/expiry');
    assert.equal(r.statusCode, 200);
    const rowOf = (body: string, name: string) => body.split('<tr>').filter((x) => x.includes(name));
    const yogRows = rowOf(r.body, 'Greek Yoghurt');
    assert.equal(yogRows.length, 2);
    assert.match(yogRows[0]!, /tomorrow/);
    assert.match(yogRows[0]!, />5<div class="mute small" style="margin:0">of 10/, 'older batch: 5 of 10 left');
    assert.match(yogRows[1]!, />10<div class="mute small" style="margin:0">of 10/);
    assert.match(rowOf(r.body, 'Farm Milk')[0]!, /1 day past/);
    assert.match(yogRows[0]!, /value="4\.20"/, 'suggested markdown about 30% off');

    r = await get('/owner/today');
    assert.match(r.body, /1 batch past best-before still on the shelf/);
    assert.match(r.body, /2 batches expiring within 3 days/);

    // Mark down: an offer until the end of the best-before day; never below cost.
    const yogBatch = (await pool.query(`SELECT id::text FROM stock_movements WHERE client_id = 'bb-1'`)).rows[0].id;
    r = await post(`/owner/expiry/${yogBatch}/markdown`, { price: '2.00' });
    assert.equal(r.statusCode, 303, r.body);
    assert.match(decodeURIComponent(String(r.headers.location)), /raised to cost/);
    const offer = (await pool.query(`SELECT price_cents::int AS p, label, to_char(ends_at AT TIME ZONE 'Australia/Sydney', 'YYYY-MM-DD HH24:MI') AS ends FROM offers WHERE product_id = 'p-yog'`)).rows[0];
    assert.equal(offer.p, 330, 'raised to cost incl GST');
    assert.equal(offer.ends, `${await day(2)} 00:00`);
    r = await app.inject({ url: '/v1/offers', headers: h });
    assert.ok(r.json().offers.some((o: { productId: string }) => o.productId === 'p-yog'), 'tills get the markdown');
    r = await get('/owner/today');
    assert.doesNotMatch(r.body, /expiring within/, 'marked down, so nothing left to do');

    // Thrown out: off stock and the batch stops showing; the newer one keeps its 10.
    r = await post(`/owner/expiry/${yogBatch}/out`, { quantity: '9' });
    assert.equal(r.statusCode, 200, 'more than is left is refused');
    r = await post(`/owner/expiry/${yogBatch}/out`, { quantity: '2' });
    assert.equal(r.statusCode, 303, r.body);
    const onHand = async (id: string) => Number((await pool.query(`SELECT sum(quantity) AS n FROM stock_movements WHERE product_id = $1`, [id])).rows[0].n);
    assert.equal(await onHand('p-yog'), 13);
    r = await get('/owner/expiry');
    assert.equal(rowOf(r.body, 'Greek Yoghurt').length, 1);
    const milkBatch = (await pool.query(`SELECT id::text FROM stock_movements WHERE client_id = 'bb-4'`)).rows[0].id;
    r = await post(`/owner/expiry/${milkBatch}/gone`, {});
    assert.equal(r.statusCode, 303);
    assert.equal(await onHand('p-milk2'), 5, 'None left changes no stock');
    r = await get('/owner/today');
    assert.doesNotMatch(r.body, /past best-before/);
    r = await post('/owner/expiry/settings', { warnDays: '0' });
    assert.equal(r.statusCode, 303);

    // Another store cannot touch these batches.
    r = await app.inject({ method: 'POST', url: '/owner/login', headers: ct, payload: enc({ email: 'other@test.example', password: 'another pass 2' }) });
    const otherCookie = String(r.headers['set-cookie']).split(';')[0]!;
    r = await app.inject({ method: 'POST', url: `/owner/expiry/${milkBatch}/out`, headers: { ...ct, cookie: otherCookie }, payload: enc({ quantity: '1' }) });
    assert.equal(r.statusCode, 303);
    assert.equal(await onHand('p-milk2'), 5);

    // Owner receives with a date; a delivery on a supplier order can carry dates too.
    r = await post('/owner/stock/item', { id: 'p-milk2', action: 'receive', quantity: '4', expires: await day(5) });
    assert.equal(r.statusCode, 303);
    assert.equal((await pool.query(`SELECT to_char(expires_on, 'YYYY-MM-DD') AS d FROM stock_movements WHERE product_id = 'p-milk2' ORDER BY id DESC LIMIT 1`)).rows[0].d, await day(5));

    // Auto orders: a supplier that takes orders today.
    r = await post('/owner/suppliers', { name: 'Dairy Co', email: 'orders@dairy.example' });
    const dairy = (await pool.query(`SELECT id FROM suppliers WHERE name = 'Dairy Co'`)).rows[0].id;
    const eight = (await pool.query<{ t: Date; dow: number }>(
      `SELECT (date_trunc('day', now() AT TIME ZONE 'Australia/Sydney') + interval '8 hours') AT TIME ZONE 'Australia/Sydney' AS t,
              extract(isodow FROM now() AT TIME ZONE 'Australia/Sydney')::int AS dow`)).rows[0]!;
    r = await post(`/owner/suppliers/${dairy}`, { name: 'Dairy Co', email: 'orders@dairy.example', [`day${eight.dow}`]: '1' });
    assert.equal(r.statusCode, 303, r.body);
    r = await get('/owner/orders');
    assert.match(r.body, /Dairy Co/);
    await pool.query(`UPDATE products SET supplier_id = $1 WHERE id = 'p-cheese'`, [dairy]);
    // 30 in, 28 sold over four weeks (1 a day): 2 left.
    await pool.query(`INSERT INTO stock_movements (store_id, product_id, quantity, reason) VALUES ('store-test', 'p-cheese', 30, 'receive')`);
    await pool.query(
      `INSERT INTO stock_movements (store_id, product_id, quantity, reason, created_at)
       SELECT 'store-test', 'p-cheese', -1, 'sale', now() - make_interval(days => g) FROM generate_series(1, 28) g`,
    );
    const early = new Date(eight.t.getTime() - 4 * 3600_000);
    assert.deepEqual(await draftDueOrders(pool, early), [], 'not before 5 am shop time');
    const made = await draftDueOrders(pool, eight.t);
    assert.equal(made.length, 1);
    const alert = (await pool.query(`SELECT low_stock_default AS d FROM stores WHERE id = 'store-test'`)).rows[0].d;
    // Next order day is a week away, plus 2 days delivery, plus 3 spare: 12 days at 1 a day, plus the alert level, less the 2 left.
    const want = Math.max(12 + alert, 2 * alert, 1) - 2;
    const lines = (await pool.query(`SELECT id, product_id, quantity FROM purchase_order_lines WHERE order_id = $1`, [made[0]])).rows;
    assert.deepEqual(lines.map((l) => [l.product_id, l.quantity]), [['p-cheese', want]]);
    assert.deepEqual(await draftDueOrders(pool, eight.t), [], 'one draft per supplier');

    r = await get('/owner/today');
    assert.match(r.body, /Order for Dairy Co is ready to check and send \(1 product\)/);
    r = await get(`/owner/orders/${made[0]}`);
    assert.match(r.body, /QuickPOS drafted this on the order day/);
    assert.match(r.body, new RegExp(`name="q_${lines[0].id}"`));
    r = await post(`/owner/orders/${made[0]}/quantities`, { [`q_${lines[0].id}`]: '7' });
    assert.equal(r.statusCode, 303);
    const sent = mailer.sent.length;
    r = await post(`/owner/orders/${made[0]}/email`, { [`q_${lines[0].id}`]: '8' });
    assert.equal(r.statusCode, 303, r.body);
    assert.equal(mailer.sent.length, sent + 1);
    assert.match(mailer.sent.at(-1)!.text, /8 x Tasty Cheese 500g/, 'quantities typed with Send are used');
    assert.equal((await pool.query(`SELECT status FROM purchase_orders WHERE id = $1`, [made[0]])).rows[0].status, 'ordered');
    r = await get('/owner/today');
    assert.doesNotMatch(r.body, /Order for Dairy Co/);
    // Already ordered today: no second draft, and what is on order counts next time.
    assert.deepEqual(await draftDueOrders(pool, eight.t), []);

    // Receiving that order at the till with a best-before date makes a batch.
    r = await app.inject({ url: '/v1/orders/open', headers: h });
    const open = r.json().orders.find((o: { id: unknown }) => String(o.id) === made[0]);
    r = await app.inject({
      method: 'POST', url: `/v1/orders/${made[0]}/receive`, headers: h,
      payload: { lines: [{ lineId: open.lines[0].lineId, quantity: 8, expiresOn: await day(20) }], staffName: 'Sam' },
    });
    assert.equal(r.statusCode, 200, r.body);
    assert.equal((await pool.query(`SELECT to_char(expires_on, 'YYYY-MM-DD') AS d FROM stock_movements WHERE ref_id = $1`, [made[0]])).rows[0].d, await day(20));
  });
});
