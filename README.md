# QuickPOS

Offline-first point of sale for Australian supermarkets, small shops and bottle shops.

The register keeps selling when the internet drops. Every amount of money is an integer number of cents. Hardware (scanner, printer, drawer, scale) sits behind interfaces because each shop's models differ.

## What is in this repo

| Path | What it is |
| --- | --- |
| `apps/register` | Flutter register app. Android first, Windows and Linux builds kept working. Local SQLite. |
| `apps/api` | Node.js + TypeScript API (Fastify) over PostgreSQL. Catalogue, changes-since pull, idempotent sales sync. |
| `packages/core-spec` | Shared money test cases (GST, 5c cash rounding, margin, below cost) run by both apps. |
| `docs/architecture.md` | How the parts fit together and the rules the code follows. |

Planned: `apps/backoffice` (owner web app) from M1 part 2.

## Status: milestone M1, first slice

Working now in the register:

- Product list with search by name (every word, any order) or barcode prefix.
- Scan: a keyboard-wedge scanner types into the search box and presses Enter; an exact barcode adds the item.
- Basket: scanning the same item again adds to its line. Tap a line to change quantity and unit price.
- Every line shows **cost, sell price and profit %**, turning red with "BELOW COST" when the price loses money. Saving a below-cost price needs a tick to confirm.
- Totals: item count, GST included, cost, profit and margin, and the cash total rounded to 5c.
- A "Show profit" switch hides cost figures when a customer can see the screen.
- A demo catalogue seeds the local database on first run.

Not yet: payments (the Pay button is disabled), receipts, shifts, CSV import, sync from the register. See the build order below.

## Setup

### Register app (Flutter)

Needs Flutter stable (tested with 3.50, Dart 3.14).

```bash
cd apps/register
flutter pub get
flutter test               # 22 tests: money rules, basket, SQLite repository, screens
flutter run -d <device>    # Android tablet/phone, or: flutter run -d windows / -d linux
```

Browser preview (demo data in memory, for reviewing the UI only; SQLite is not used on web):

```bash
flutter run -d chrome -t lib/main_web_preview.dart
```

Windows and Linux use SQLite through FFI (`sqflite_common_ffi`). On Linux you need `libsqlite3-dev` installed; on Windows the plugin ships `sqlite3.dll`.

### API (Node.js + PostgreSQL)

Needs Node 22+ and PostgreSQL 16 (or Docker).

```bash
docker compose up -d                     # local Postgres on :5432
cd apps/api
cp .env.example .env
npm install
npm run migrate                          # applies migrations/*.sql
npm run dev                              # http://localhost:3000/health
TEST_DATABASE_URL=postgres://... npm test  # uses and WIPES that database
```

`npm run dev` and `npm run migrate` read `apps/api/.env` if it exists.

Endpoints (all need an `x-store-id` header until auth lands in M3):

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/health` | Database reachable |
| GET | `/v1/products?since=&q=&limit=` | Products changed since a cursor, for register pull |
| GET | `/v1/products/barcode/:code` | Lookup by barcode |
| PUT | `/v1/products` | Create or update up to 1,000 products (back office, import) |
| POST | `/v1/sync/sales` | Register outbox push. Idempotent on sale id; totals and GST recomputed on the server |

## Architecture overview

```
 In the shop                                   Cloud
┌───────────────────────────────┐            ┌──────────────────────────┐
│ Register app (Flutter)        │  sales up  │ API (Fastify, TypeScript)│
│  UI ─ Basket ─ money rules    │ ─────────▶ │  products, sync, ...     │
│  ProductRepository (SQLite)   │ ◀───────── │                          │
│  Outbox (M5)                  │ prices down│ PostgreSQL (cents,       │
│  HardwareKit: scanner,        │            │  stock as movements)     │
│   printer, drawer, scale      │            └──────────────────────────┘
└──────────┬────────────────────┘
           │ amount out, result back (M4, Linkly)
     Card terminal (shop's own bank EFTPOS)
```

More detail in [docs/architecture.md](docs/architecture.md).

## Rules the code follows

1. Money is integer cents everywhere. No doubles, no floats.
2. Shelf prices include GST. GST in a price is `price / 11`, worked out once on the taxable total.
3. Cost prices are **ex GST** (as suppliers invoice). Profit % is gross margin on the ex-GST sell price: `(sell ex GST − cost) / sell ex GST`.
4. Cash totals round to the nearest 5c; card totals don't.
5. Each sale line snapshots cost, shelf price and GST flag so later price changes never alter history.
6. Stock is the sum of movements, never one number that gets overwritten.
7. Register-made ids make sync retries safe; the server ignores duplicates.

## Build order

| Milestone | Scope |
| --- | --- |
| **M1 Catalogue** | ✅ register product list, scan/search, basket with cost/sell/profit. Next: CSV/Excel import, back office product screens, register pulls from API |
| M2 Register core | Cash payment with denominations 5c to $100, receipt, park/recall, save sale + outbox in one SQLite transaction |
| M3 Staff and shifts | PIN login, roles, clock in/out, till count at clock out |
| M4 Payments | Linkly card terminal adapter with manual-confirm on lost connection, transfer, Uber Eats/DoorDash tenders |
| M5 Sync and reports | Outbox push, daily sales, settlement and day lock |
| M6–M8 | Stock control, offers and member pricing (never below cost), history, returns, polish |
