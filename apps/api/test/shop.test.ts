import { test } from 'node:test';
import assert from 'node:assert/strict';
import { dayJournal, ean13Bits, priceForMargin, validEan13 } from '../src/owner/shop.ts';

const codes = { sales: '200', gstFreeSales: '210', gst: '820', rounding: '860', cash: '090', card: '091', transfer: '090', ubereats: '092', doordash: '093' };

test('EAN-13 check digit and bars', () => {
  assert.ok(validEan13('9310055536005'));
  assert.ok(!validEan13('9310055536006'));
  const bits = ean13Bits('9310055536005')!;
  assert.equal(bits.length, 95);
  assert.ok(bits.startsWith('101') && bits.endsWith('101') && bits.slice(45, 50) === '01010');
  assert.equal(ean13Bits('036000291452')?.length, 95, 'UPC-A gets a leading 0');
  assert.equal(ean13Bits('12345'), null);
});

test('suggested price keeps the margin and ends in 9c', () => {
  // 50% margin on $2.00 cost ex GST: $4.00 ex, $4.40 incl, shown as $4.49.
  assert.equal(priceForMargin(200, 5000, false), 449);
  assert.equal(priceForMargin(200, 5000, true), 409);
  assert.equal(priceForMargin(200, 10000, false), null);
});

test('a day journal balances, with and without Xero adding GST', () => {
  const day = { day: '2026-12-15', totalCents: 10_998, gstCents: 818, gstFreeCents: 2000, roundingCents: 2, tenders: { cash: 5000, card: 6000 } };
  const sum = (xero: boolean) => dayJournal(day, codes, xero).reduce((a, l) => a + l.amountCents, 0);
  assert.equal(sum(false), 0);
  const xero = dayJournal(day, codes, true);
  const ex = -xero.find((l) => l.xeroTax === 'GST on Income')!.amountCents;
  assert.equal(ex, 10_998 - 2000 - 818);
  assert.equal(sum(true), Math.round(ex / 10), 'Xero adds GST on the sales line');
  assert.ok(xero.every((l) => l.account !== '820'), 'no separate GST line for Xero');
  const rounding = dayJournal(day, codes, false).find((l) => l.account === '860')!;
  assert.equal(rounding.amountCents, -2);
});
