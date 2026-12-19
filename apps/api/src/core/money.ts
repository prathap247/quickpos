/**
 * Money rules for QuickPOS. Every amount is an integer number of cents.
 * Mirrors apps/register/lib/core/money.dart; both are checked against
 * packages/core-spec/vectors.json so they cannot drift apart.
 */

/** Integer division rounded half away from zero. b must be positive. */
export function roundDiv(a: number, b: number): number {
  if (!Number.isSafeInteger(a) || !Number.isSafeInteger(b) || b <= 0) {
    throw new RangeError(`roundDiv needs integers and b > 0, got ${a}, ${b}`);
  }
  if (a >= 0) return Math.floor((2 * a + b) / (2 * b));
  return -Math.floor((-2 * a + b) / (2 * b));
}

/** GST contained in a GST-inclusive price (Australia, 10%): price / 11. */
export const gstIncluded = (priceCents: number): number => roundDiv(priceCents, 11);

/** Price without GST. GST-free goods are already ex GST. */
export const exGst = (priceCents: number, gstFree: boolean): number =>
  gstFree ? priceCents : priceCents - gstIncluded(priceCents);

/** Rounds a cash amount to the nearest 5 cents. */
export function roundCash(cents: number): number {
  if (cents < 0) return -roundCash(-cents);
  const r = cents % 5;
  return r <= 2 ? cents - r : cents + 5 - r;
}

/** Gross margin on the ex-GST sell price in basis points; null if sell is 0. */
export function marginBasisPoints(priceCents: number, costCents: number, gstFree: boolean): number | null {
  const sell = exGst(priceCents, gstFree);
  if (sell === 0) return null;
  return roundDiv((sell - costCents) * 10000, sell);
}

/** True when selling at priceCents would lose money against cost (ex GST). */
export const isBelowCost = (priceCents: number, costCents: number, gstFree: boolean): boolean =>
  exGst(priceCents, gstFree) < costCents;

/** Lowest GST-inclusive price that still covers cost (offers never go below it). */
export function costFloorCents(costCents: number, gstFree: boolean): number {
  if (gstFree) return costCents;
  let p = Math.ceil((costCents * 11) / 10);
  while (p > 0 && !isBelowCost(p - 1, costCents, false)) p--;
  while (isBelowCost(p, costCents, false)) p++;
  return p;
}
