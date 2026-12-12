# Architecture

## Register app (`apps/register`)

```
lib/
  core/money.dart          integer-cent rules: GST, 5c rounding, margin, below cost, formatting
  domain/product.dart      Product (price inc GST, cost ex GST)
  domain/basket.dart       Basket (ChangeNotifier) and BasketLine snapshots
  data/database.dart       SQLite open + ordered migrations (Android plugin, FFI on desktop)
  data/product_repository.dart  ProductRepository interface + SQLite implementation
  data/demo_catalogue.dart seed data until import/sync exist
  hardware/hardware.dart   BarcodeScanner, ReceiptPrinter, CashDrawer, Scale + stand-ins
  ui/                      register screen, line edit dialog, theme
```

Choices:

- **No state management package.** `ChangeNotifier` + `ListenableBuilder` keeps the app small and fast. Add one only if screens start sharing a lot of state.
- **Repository interface.** The UI only knows `ProductRepository`. Widget tests use an in-memory fake; sync will write through the SQLite implementation.
- **Local schema mirrors the server.** `sales`, `sale_lines` and `outbox` tables already exist so M2 adds no breaking migration.
- **Hardware behind interfaces.** `HardwareKit` bundles a scanner, printer, drawer and scale. Today: keyboard-wedge scanner (the search box takes scanner input; `KeyboardWedgeScanner` detects fast keystrokes for screens without a text field), a printer that logs, no drawer, no scale. Real drivers (ESC/POS over USB/network, serial scales, Android SDK scanners like Sunmi) are new implementations, chosen per shop.
- **Responsive layout.** At 900 px and wider the basket sits on the right; narrower screens stack it below.

## API (`apps/api`)

```
src/core/money.ts      same rules as the Dart core, same test vectors
src/db/pool.ts         pg pool; int8 parsed to number with a safe-integer check
src/db/migrate.ts      applies migrations/*.sql in order under an advisory lock
src/routes/products.ts list/changes-since, barcode lookup, batch upsert
src/routes/sync.ts     idempotent sales push; writes lines, payments, stock movements
src/app.ts             buildApp({ pool }) so tests use app.inject()
```

- **Multi-store from day one.** Every table carries `store_id`. Until auth (M3) the store comes from the `x-store-id` header.
- **Server recomputes totals.** The register sends lines; the server works out total and GST itself.
- **Changes-since cursor** has microsecond precision so a pull never repeats or skips the boundary row.

## Shared rules (`packages/core-spec/vectors.json`)

The Dart and TypeScript money code both run this file in their tests. Change a rule there first, then make both pass.

## Open questions

- Profit % is margin on ex-GST sell price, with cost stored ex GST. Confirm this matches how the pilot shop reads profit.
- Weighed items (quantity in grams) are not modelled yet; quantity is a whole number.
- Below-cost manual prices are allowed after a tick. M3 can turn that into a manager PIN approval.
