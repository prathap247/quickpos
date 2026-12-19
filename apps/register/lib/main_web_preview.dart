import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'data/demo_catalogue.dart';
import 'data/member_repository.dart';
import 'data/memory_product_repository.dart';
import 'data/sale_repository.dart';
import 'data/staff_repository.dart';
import 'data/stock_repository.dart';
import 'domain/checkout.dart';
import 'domain/member.dart';
import 'domain/offer.dart';
import 'domain/product.dart';
import 'domain/staff.dart';
import 'hardware/hardware.dart';
import 'services.dart';

/// Browser preview for reviewing the UI. Uses in-memory products and sales
/// because SQLite is not wired up for web. Not a supported target.
/// Build: flutter build web -t lib/main_web_preview.dart
/// Preview-only extras: loose bananas sold per kg (scale code 00123; try
/// scanning 2000123003993, a \$3.99 label), a carton of 24 that sells from
/// the single cans' stock, and a mix-and-match deal on chips and chocolate.
const previewExtras = [
  Product(id: 'p-bananas-kg', name: 'Bananas (per kg)', barcodes: ['00123'], priceCents: 399, costCents: 200, gstFree: true, category: 'Fruit & veg', soldByWeight: true),
  Product(id: 'p-lager-can', name: 'Lager 375ml can', barcodes: ['9300000000019'], priceCents: 400, costCents: 180, category: 'Liquor', ageRestricted: true),
  Product(id: 'p-lager-24', name: 'Lager carton 24 x 375ml', barcodes: ['9300000000026'], priceCents: 6500, costCents: 4320, category: 'Liquor', ageRestricted: true, packOfId: 'p-lager-can', packUnits: 24),
];

void main() {
  final sales = MemorySaleRepository();
  final catalogue = [...demoCatalogue, ...previewExtras];
  runApp(QuickPosApp(
    services: RegisterServices(
      products: MemoryProductRepository(catalogue),
      sales: sales,
      checkout: Checkout(registerId: 'web-preview'),
      hardware: HardwareKit(),
      staff: MemoryStaffRepository(demoStaff()),
      shifts: MemoryShiftRepository(sales),
      demoHints: true,
      members: MemoryMemberRepository(const [
        Member(id: 'm-1', name: 'Priya Sharma', phone: '0412 345 678', cardCode: 'M1001'),
        Member(id: 'm-2', name: 'Tom Nguyen', phone: '0400 111 222', cardCode: 'M1002'),
      ]),
      offers: MemoryOfferRepository([
        // A near-expiry offer on the third product, for everyone.
        Offer(id: 'o-1', productId: demoCatalogue[3].id, priceCents: demoCatalogue[3].priceCents * 6 ~/ 10, label: 'Near expiry'),
        // Any 2 of chips and chocolate for \$9.
        const Offer(id: 'o-2', productId: 'p-chips-175', productIds: ['p-chips-175', 'p-choc-200'], buyQuantity: 2, priceCents: 900, label: '2 for \$9'),
      ]),
      stock: MemoryStockRepository(sales,
          start: {
            for (final (i, p) in demoCatalogue.indexed) p.id: i == 2 ? 0 : i == 5 ? 3 : 6 + (i * 7) % 30,
            'p-bananas-kg': 18500,
            'p-lager-can': 72,
          },
          names: {for (final p in catalogue) p.id: p.name}),
    ),
  ));
}
