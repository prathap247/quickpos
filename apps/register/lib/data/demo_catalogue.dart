import '../domain/product.dart';

/// A small Australian-style catalogue so the register is usable before the
/// CSV import (M1 part 2) and API sync exist. Costs are ex GST.
const demoCatalogue = <Product>[
  Product(id: 'p-milk-2l', name: 'Full Cream Milk 2L', barcodes: ['9300633603000'], priceCents: 350, costCents: 260, gstFree: true, category: 'Dairy'),
  Product(id: 'p-bread-white', name: 'White Sandwich Bread 650g', barcodes: ['9310055536000'], priceCents: 400, costCents: 250, gstFree: true, category: 'Bakery'),
  Product(id: 'p-bananas', name: 'Bananas (each)', barcodes: ['2000001000001'], priceCents: 85, costCents: 45, gstFree: true, category: 'Fruit & veg'),
  Product(id: 'p-eggs-12', name: 'Free Range Eggs 12pk', barcodes: ['9300652000123'], priceCents: 750, costCents: 520, gstFree: true, category: 'Dairy'),
  Product(id: 'p-cola-1-25', name: 'Cola 1.25L', barcodes: ['9300675024235'], priceCents: 350, costCents: 160, category: 'Drinks'),
  Product(id: 'p-water-600', name: 'Spring Water 600ml', barcodes: ['9310088000600'], priceCents: 250, costCents: 60, category: 'Drinks'),
  Product(id: 'p-chips-175', name: 'Potato Chips Salted 175g', barcodes: ['9310015240000'], priceCents: 495, costCents: 260, memberPriceCents: 420, category: 'Snacks'),
  Product(id: 'p-choc-200', name: 'Milk Chocolate Block 180g', barcodes: ['9300617003000'], priceCents: 600, costCents: 330, category: 'Snacks'),
  Product(id: 'p-coffee-200', name: 'Instant Coffee 200g', barcodes: ['9300605000200'], priceCents: 1400, costCents: 900, memberPriceCents: 1250, gstFree: true, category: 'Pantry'),
  Product(id: 'p-detergent-1l', name: 'Dishwashing Liquid 1L', barcodes: ['9300701000100'], priceCents: 450, costCents: 230, category: 'Household'),
  Product(id: 'p-toilet-12', name: 'Toilet Paper 12 Rolls', barcodes: ['9310000012120'], priceCents: 990, costCents: 610, category: 'Household'),
  Product(id: 'p-beer-6pk', name: 'Lager 6 x 375ml', barcodes: ['9300830006375'], priceCents: 2499, costCents: 1700, category: 'Liquor', ageRestricted: true),
  Product(id: 'p-wine-red', name: 'Shiraz 750ml', barcodes: ['9300727750001'], priceCents: 1800, costCents: 1050, category: 'Liquor', ageRestricted: true),
  Product(id: 'p-ice-5kg', name: 'Party Ice 5kg', barcodes: ['9300000500005'], priceCents: 600, costCents: 250, category: 'Frozen'),
  // A department key: the cashier types the price.
  Product(id: 'p-dept-produce', name: 'Fruit & veg', priceCents: 0, costCents: 0, gstFree: true, category: 'Fruit & veg', openPrice: true),
];
