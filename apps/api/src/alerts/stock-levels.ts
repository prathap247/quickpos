import type pg from 'pg';

/** Days of sales used for "sold" and "days left". */
export const SALES_DAYS = 28;
/** A suggested order covers this many days of sales above the alert level. */
export const COVER_DAYS = 14;

export type StockState = 'ok' | 'low' | 'out';

export interface StockLevel {
  id: string;
  name: string;
  category: string | null;
  supplier: string | null;
  supplierId: string | null;
  costCents: number;
  priceCents: number;
  /** Units, or grams for weighed products. */
  onHand: number;
  /** Units, or grams for weighed products (the product's level is in kg). */
  alertAt: number;
  ownAlert: boolean;
  kg: boolean;
  active: boolean;
  /** Sold in the last SALES_DAYS days, in the same unit as onHand. */
  sold: number;
  lastSold: string | null;
  state: StockState;
  /** Days until it runs out at the recent rate; null when it has not sold. */
  daysLeft: number | null;
  /** How many to order, in the same unit as onHand; 0 when not low. */
  suggest: number;
  /** Value at cost of what is on hand (never negative). */
  valueCents: number;
}

export interface LevelFilter {
  q?: string;
  category?: string;
  supplierId?: string;
  archived?: boolean;
  ids?: string[];
}

const like = (q: string) => q.replace(/[\\%_]/g, (c) => '\\' + c);

/**
 * Stock on hand for a store's products (not packs: their stock is the
 * single's), with sales speed, days left and a suggested order.
 */
export async function stockLevels(pool: pg.Pool | pg.PoolClient, storeId: string, f: LevelFilter = {}): Promise<StockLevel[]> {
  const def = (await pool.query<{ d: number }>(`SELECT low_stock_default AS d FROM stores WHERE id = $1`, [storeId])).rows[0]?.d ?? 5;
  const { rows } = await pool.query<{
    id: string; name: string; category: string | null; supplier: string | null; supplier_id: string | null;
    cost_cents: string; price_cents: string; on_hand: string; reorder_at: number | null; kg: boolean; active: boolean;
    sold: string; last_sold: Date | null;
  }>(
    `SELECT p.id, p.name, p.category, s.name AS supplier, p.supplier_id, p.cost_cents, p.price_cents, p.reorder_at,
            p.sold_by_weight AS kg, p.active,
            coalesce((SELECT sum(m.quantity) FROM stock_movements m WHERE m.store_id = p.store_id AND m.product_id = p.id), 0) AS on_hand,
            coalesce((SELECT -sum(m.quantity) FROM stock_movements m
                       WHERE m.store_id = p.store_id AND m.product_id = p.id AND m.reason = 'sale'
                         AND m.created_at > now() - make_interval(days => $7)), 0) AS sold,
            (SELECT max(m.created_at) FROM stock_movements m
              WHERE m.store_id = p.store_id AND m.product_id = p.id AND m.reason = 'sale') AS last_sold
       FROM products p LEFT JOIN suppliers s ON s.id = p.supplier_id
      WHERE p.store_id = $1 AND p.pack_of IS NULL AND p.active = NOT $2
        AND ($3 = '' OR p.name ILIKE '%' || $3 || '%' OR p.id IN (SELECT product_id FROM barcodes WHERE store_id = $1 AND code = $8))
        AND ($4 = '' OR coalesce(p.category, '') = $4)
        AND ($5 = '' OR coalesce(p.supplier_id, '') = $5)
        AND ($6::text[] IS NULL OR p.id = ANY($6))
      ORDER BY p.name LIMIT 3000`,
    [storeId, f.archived ?? false, like(f.q ?? ''), f.category ?? '', f.supplierId ?? '', f.ids ?? null, SALES_DAYS, f.q ?? ''],
  );
  return rows.map((r) => {
    const unit = r.kg ? 1000 : 1;
    const onHand = Number(r.on_hand);
    const alertAt = (r.reorder_at ?? def) * unit;
    const sold = Math.max(0, Number(r.sold));
    const perDay = sold / SALES_DAYS;
    const state: StockState = onHand <= 0 ? 'out' : onHand <= alertAt ? 'low' : 'ok';
    const daysLeft = perDay > 0 ? Math.max(0, Math.floor(onHand / perDay)) : null;
    let suggest = 0;
    if (state !== 'ok') {
      const target = Math.max(Math.ceil(perDay * COVER_DAYS) + alertAt, 2 * alertAt, unit);
      suggest = Math.max(0, target - Math.max(0, onHand));
      if (r.kg) suggest = Math.ceil(suggest / 1000) * 1000;
    }
    return {
      id: r.id, name: r.name, category: r.category, supplier: r.supplier, supplierId: r.supplier_id,
      costCents: Number(r.cost_cents), priceCents: Number(r.price_cents), onHand, alertAt, ownAlert: r.reorder_at != null,
      kg: r.kg, active: r.active, sold, lastSold: r.last_sold ? r.last_sold.toISOString() : null, state, daysLeft, suggest,
      valueCents: Math.round((Math.max(0, onHand) * Number(r.cost_cents)) / unit),
    };
  });
}

/** A stock quantity: units, or grams shown as kg for weighed products. */
export const qtyText = (n: number, kg: boolean) => (kg ? `${(n / 1000).toFixed(3)} kg` : String(n));
