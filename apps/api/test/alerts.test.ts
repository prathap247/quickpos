import { test } from 'node:test';
import assert from 'node:assert/strict';
import { isEmail, mailerFromEnv, resendMailer } from '../src/alerts/email.ts';
import { lowStockEmail, morningSummary } from '../src/alerts/low-stock.ts';
import type { StockLevel } from '../src/alerts/stock-levels.ts';
import { parseQty } from '../src/owner/stock.ts';

const item = (o: Partial<StockLevel>): StockLevel => ({
  id: 'p', name: 'Thing', category: null, supplier: null, supplierId: null, costCents: 100, priceCents: 200, onHand: 1,
  alertAt: 5, ownAlert: false, kg: false, active: true, sold: 0, lastSold: null, state: 'low', daysLeft: null, suggest: 9,
  valueCents: 100, ...o,
});

test('quantities typed on the owner page', () => {
  assert.equal(parseQty('12', false), 12);
  assert.equal(parseQty('1.5', false), undefined, 'whole units only');
  assert.equal(parseQty('-3', false), undefined, 'no minus unless an adjustment');
  assert.equal(parseQty('-3', false, true), -3);
  assert.equal(parseQty('1.250 kg', true), 1250);
  assert.equal(parseQty('2', true), 2000);
  assert.equal(parseQty('abc', true), undefined);
});

test('email addresses', () => {
  assert.ok(isEmail('owner@shop.com.au'));
  assert.ok(!isEmail('owner@shop'));
  assert.ok(!isEmail('a b@shop.com'));
  assert.ok(!isEmail('<x>@shop.com'));
});

test('daily email groups by supplier, out first, and escapes names', () => {
  const e = lowStockEmail('My <Shop>', [
    item({ name: 'Zinc', supplier: 'Acme', state: 'low' }),
    item({ name: 'Apples <b>', supplier: 'Acme', state: 'out', onHand: 0 }),
    item({ name: 'Bananas', kg: true, onHand: 1500, alertAt: 2000, suggest: 3000, daysLeft: 1 }),
  ]);
  assert.equal(e.subject, 'My <Shop>: 1 out of stock, 2 running low');
  assert.doesNotMatch(e.html, /<b>'|Apples <b>/);
  assert.match(e.html, /My &#60;Shop&#62;/);
  assert.ok(e.text.indexOf('Apples') < e.text.indexOf('Zinc'), 'out before low within a supplier');
  assert.ok(e.text.indexOf('Acme') < e.text.indexOf('No supplier'));
  assert.match(e.text, /Bananas: 1\.500 kg on hand, alert at 2\.000 kg, runs out 1 day, order 3\.000 kg/);
});

test('Resend mailer posts JSON and reports a refusal', async () => {
  const calls: { url: string; init: RequestInit }[] = [];
  const ok = (async (url: string, init: RequestInit) => {
    calls.push({ url, init });
    return new Response('{"id":"1"}', { status: 200 });
  }) as unknown as typeof fetch;
  await resendMailer('re_test', 'QuickPOS <alerts@shop.example>', ok).send({ to: ['a@b.co'], subject: 'S', html: '<p>h</p>', text: 't' });
  assert.equal(calls[0]!.url, 'https://api.resend.com/emails');
  assert.equal((calls[0]!.init.headers as Record<string, string>).authorization, 'Bearer re_test');
  assert.deepEqual(JSON.parse(String(calls[0]!.init.body)).to, ['a@b.co']);
  const bad = (async () => new Response('{"message":"domain not verified"}', { status: 403 })) as unknown as typeof fetch;
  await assert.rejects(resendMailer('k', 'f@x.co', bad).send({ to: ['a@b.co'], subject: 'S', html: '', text: '' }), /403.*domain not verified/);
  assert.equal(mailerFromEnv({}), undefined);
  assert.equal(mailerFromEnv({ RESEND_API_KEY: 'k', ALERT_FROM_EMAIL: 'a@b.co' })?.name, 'Resend');
});

test('morning summary: yesterday against last week, then what needs the owner, with links', () => {
  const y = { day: 'Sat 19 Dec', sales: 123450, bills: 87, prevSales: 100000, prevBills: 80 };
  const m = morningSummary('My <Shop>', y, [
    { text: 'Front till: cash short $5.00 at end of day', href: '/owner?date=2026-12-19', tone: 'bad' },
    { text: '2 cost rises waiting for a new price (one tap each)', href: '/owner/products/costs', tone: 'warn' },
  ], 'https://pos.example');
  assert.match(m.text, /Yesterday \(Sat 19 Dec\): \$1,234\.50 from 87 customers \(\+23% on last week\)\./);
  assert.match(m.text, /- Front till: cash short \$5\.00 at end of day \(https:\/\/pos\.example\/owner\?date=2026-12-19\)/);
  assert.match(m.html, /My &#60;Shop&#62;/);
  assert.match(m.html, /href="https:\/\/pos\.example\/owner\/products\/costs"/);
  assert.match(morningSummary('S', { ...y, prevSales: 0 }, []).text, /All clear/);
});
