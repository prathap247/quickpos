import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { gstIncluded, isBelowCost, marginBasisPoints, roundCash } from '../src/core/money.ts';

// Same vectors as the Flutter register's test/money_test.dart.
const v = JSON.parse(readFileSync(new URL('../../../packages/core-spec/vectors.json', import.meta.url), 'utf8'));

test('GST included in a price', () => {
  for (const c of v.gstIncluded) assert.equal(gstIncluded(c.priceCents), c.expected, JSON.stringify(c));
});
test('cash rounds to 5 cents', () => {
  for (const c of v.cashRounding) assert.equal(roundCash(c.cents), c.expected, JSON.stringify(c));
});
test('margin on ex-GST sell price', () => {
  for (const c of v.marginPercent)
    assert.equal(marginBasisPoints(c.priceCents, c.costCents, c.gstFree), c.expectedBasisPoints, JSON.stringify(c));
});
test('below cost check', () => {
  for (const c of v.belowCost) assert.equal(isBelowCost(c.priceCents, c.costCents, c.gstFree), c.expected, JSON.stringify(c));
});
