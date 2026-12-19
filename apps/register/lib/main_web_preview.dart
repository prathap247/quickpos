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
import 'domain/staff.dart';
import 'hardware/hardware.dart';
import 'services.dart';

/// Browser preview for reviewing the UI. Uses in-memory products and sales
/// because SQLite is not wired up for web. Not a supported target.
/// Build: flutter build web -t lib/main_web_preview.dart
void main() {
  final sales = MemorySaleRepository();
  runApp(QuickPosApp(
    services: RegisterServices(
      products: MemoryProductRepository(demoCatalogue),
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
      ]),
      stock: MemoryStockRepository(sales,
          start: {for (final (i, p) in demoCatalogue.indexed) p.id: i == 2 ? 0 : i == 5 ? 3 : 6 + (i * 7) % 30},
          names: {for (final p in demoCatalogue) p.id: p.name}),
    ),
  ));
}
