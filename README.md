# QuickPOS

Offline-first point of sale for Australian supermarkets, small shops and bottle shops.

The register keeps selling when the internet drops. Every amount of money is an integer number of cents. Hardware (scanner, printer, drawer, scale) sits behind interfaces because each shop's models differ.

## What is in this repo

| Path | What it is |
| --- | --- |
| `apps/register` | Flutter register app. Android first, Windows and Linux builds kept working. Local SQLite. |
| `apps/api` | Node.js + TypeScript API (Fastify) over PostgreSQL. Catalogue, changes-since pull, idempotent sales sync. |
| `packages/core-spec` | Shared money test cases run by both apps, and an example sale payload that the register produces and the API accepts. |
| `docs/architecture.md` | How the parts fit together and the rules the code follows. |

Planned: `apps/backoffice` (owner web app) from M1 part 2.

## Status: M1 catalogue, M2 cash sale, M3 staff and shifts, M4 payments, returns, M5 sync, inventory, members and offers, back office

Working now in the register:

- Product list with search by name (every word, any order) or barcode prefix.
- Scan: a keyboard-wedge scanner types into the search box and presses Enter; an exact barcode adds the item.
- Basket: scanning the same item again adds to its line. Tap a line to change quantity and unit price.
- Every line shows **cost, sell price and profit %**, turning red with "BELOW COST" when the price loses money. Saving a below-cost price needs a tick to confirm.
- Totals: item count, GST included, cost, profit and margin, and the cash total rounded to 5c.
- A "Show profit" switch hides cost figures when a customer can see the screen.
- A demo catalogue seeds the local database on first run.

M2 cash sale:

- Pay opens the cash screen: tap the notes and coins handed over ($100 down to 5c), Undo or Clear, or use Exact cash and quick note buttons ($10, $20, $50).
- Cash due is the total rounded to 5c; the rounding is stored as its own amount. Change due shows as soon as enough is tendered.
- Complete sale saves the sale, its lines, the payment (tendered and change) and an outbox row in one SQLite transaction. Ids are UUID v7 made on the register.
- The receipt is laid out as a tax invoice (store name, ABN, date, items, GST-free marks, GST included, rounding, cash and change), sent to the printer interface, and the drawer is opened. A printer fault never loses a saved sale.
- The change screen shows the receipt and a Next customer button that clears the basket.

Products (inventory icon in the register's top bar):

- Product list with search, profit % and cost for each item.
- Add or edit a product: barcode (scan into the field; several allowed), name, category, cost ex GST, sell price inc GST, member price, GST-free. Profit shows live; a barcode already used by another product is refused.
- Scanning an unknown barcode at the register offers **Add product**, then puts the new item straight in the basket (front desk deliveries).
- **Import** from CSV or Excel (.xlsx): columns are matched from the header (APN/EAN/barcode, description/name, cost, sell/RRP, member, GST, category) and can be changed. Every row is checked first: missing or bad prices and duplicate barcodes are skipped; no cost, no barcode, or selling below cost are warnings. Existing barcodes update the product. Nothing is saved until you press Import. A sample file is at `apps/register/assets/sample-products.csv` and in the app under "Try the sample file".

M3 staff and shifts:

- The register opens on a **PIN pad** (4 to 6 digits, on screen or keyboard). PINs are stored only as salted SHA-256 hashes, and each PIN must be unique.
- Roles: cashier, manager, owner. A new register starts with one Owner, PIN `1234`; the login screen warns until it is changed. The phone preview has demo staff: Sam 1111 (cashier), Alex 2222 (manager), Owner 1234.
- **Start shift**: count the float in the drawer by denomination. One open shift per register; every sale is tagged with the shift.
- The staff name in the top bar opens **Lock** (keeps the shift and basket for the same person), **End shift** and, for managers and owners, **Staff**.
- If someone else's shift is open, a cashier is asked to wait; a manager or owner can end that shift.
- **End shift**: count the drawer blind first, then see opening float + cash from sales = expected, counted, and Over, Short or Balanced, with a note. Closing saves the shift, queues it for the API and prints a shift report.
- **Staff** screen: managers add cashiers and reset their PINs; the owner manages everyone. Staff can be set to not log in.

M4 payments:

- Pay opens one payment screen with **Cash, Card, Bank transfer, Uber Eats and DoorDash**. Payments can be **split**: cash handed over that does not cover the rest is taken as part payment, and card or transfer can be for part of the amount.
- Only cash that settles the sale is rounded to 5c; card, transfer and delivery pay exact cents. Once money is taken the sale must be finished.
- **Card** goes to the card machine through the `PaymentTerminal` interface. Approved: the auth code and card type go on the receipt. Declined: the cashier chooses Try again or another method. Nothing retries by itself, so it never loops or double-charges.
- **Card machine not responding / connection lost**: the cashier checks the machine's screen or slip and presses "It says APPROVED" (optional auth code) or "Not approved". Hand-confirmed payments are flagged on the receipt, the shift report and in sync, for checking against the terminal settlement.
- **Phone orders (MOTO)**: switch on "Phone order" to key the card on the card machine.
- **Bank transfer**: amount and optional reference, confirmed once the money shows in the bank app. **Uber Eats / DoorDash**: needs the order number; kept out of the drawer and shown separately on the shift report.
- The terminal is simulated for now (the preview shows Approve, Decline and Lose connection buttons). A real integration (for example Linkly Cloud) is a new `PaymentTerminal` implementation.
- Shift report and end-of-shift check list takings by tender; expected cash uses cash only.

Sales history and returns (receipt icon in the top bar):

- Recent sales and refunds, newest first; search by receipt number. Open one to see its receipt, **Reprint** a copy, or **Return items**.
- Choose lines and quantities to return, or Return all. You can never return more than was sold minus what was already returned.
- Money goes back as cash (rounded to 5c), to card through the card machine (same declined / lost-connection handling as sales), by bank transfer, or through Uber Eats / DoorDash, defaulting to how the sale was paid.
- A cashier needs a **manager PIN** to refund; a manager or owner approves their own. The approver is saved on the refund.
- A refund is its own receipt ("REFUND / ADJUSTMENT NOTE", naming the original sale) with negative quantities and amounts, linked to the original sale and lines. It counts in the shift's cash and shows as Refunds on the shift report. The API puts the stock back.
- To change a past sale, return the items and ring up a new sale, so every receipt stays as printed.

M5 sync with the API (cloud icon in the top bar):

- **Connect this till** on the Sync screen (managers and owners) with the server address and the store owner's email and password. Until it is set, everything stays on the register.
- Sales, refunds, closed shifts and products added or edited on the register wait in the local **outbox** and are sent in order, in batches of 100, to `POST /v1/sync/sales`, `POST /v1/sync/shifts` and `PUT /v1/products`. The API ignores anything it already has, so a resend is harmless.
- Product changes are **pulled** from `GET /v1/products` with a cursor (server wins); products made inactive in the back office disappear from the register.
- Runs in the background every 15 seconds and right after a sale. Selling never waits for it. Offline, it retries with backoff (30 seconds up to 10 minutes) and catches up when the server is back.
- A row the server refuses (for example a barcode already used by another product) is parked with its error so it never blocks the rest. The Sync screen lists them with "Try refused items again".
- The icon shows synced, sending (with the count waiting), offline, or not set up.
- Checked end to end against the real API: a product push, a split cash/card sale and a refund arrive with stock moved.
- The browser preview has no server, so sync is off there.

Server login (for putting the server online):

- Each store has an owner account (created with `npm run cli -- create-store ...`). The owner signs in once on a till to connect it; the server gives that till its own key and the password is not saved on the till.
- Every data request needs a valid till key; the store comes from the key, never from the request. Wrong passwords are limited to 5 tries in 15 minutes. Passwords are stored with scrypt and till keys as SHA-256 hashes.
- A lost till is blocked with `revoke-device`; other tills keep working.
- The server ships as a Docker image (`apps/api/Dockerfile`). See [docs/deploy.md](docs/deploy.md) for the free test setup and the move to Azure.

Inventory:

- **Stock** screen (warehouse icon): every product's stock on hand, lowest stock in red.
- **Receive delivery** (anyone): scan the product, enter the quantity and the cost per unit; a new cost updates the product.
- **Adjust** (manager PIN): remove damaged, expired or stolen stock, or add stock that was found, with the reason recorded.
- **Count** (manager PIN): enter what is on the shelf; the difference is recorded as a stocktake move.
- Every sale takes stock out and every refund puts it back, in the same save as the sale, so stock is right offline.
- On hand = the server's level for the whole store (`GET /v1/stock`, pulled after each sync) + this till's moves the server has not counted yet. Deliveries, adjustments and counts go to `POST /v1/sync/stock`.
- When a till connects to a store with no products yet, it sends its catalogue first, so sales and stock count on the server.
- **Running low**: each product can have its own "Low stock alert at" level (product edit screen); otherwise the store's default (5, changed on the owner page). The till shows "running low" / "out of stock".
- Owner page: **Stock** tab with stock value at cost, Running low and Out of stock tiles (tap to filter), stock on hand (lowest first), the store's low stock setting, and the latest deliveries, adjustments and counts.

Checkout extras:

- **Park and Recall** (above the basket): put a sale aside with an optional note, serve the next customer, bring it back later. Parked sales stay on that till.
- **Members**: "Add member" finds a member by scanning their card, typing their mobile, or name, or signs a new one up. Member prices and members-only offers apply at once; prices changed by hand stay. The receipt shows the member, each saving and "You saved".
- **Offers** (⋮ menu, manager): member offers and daily offers (such as near-expiry), until close, 3 days, 7 days or no end. An offer price below cost is raised to the lowest price that covers cost, on the till and on the server. The till always picks the lowest of shelf, member price and live offers.
- **18+ check**: products marked "18+ only" (liquor, tobacco; set on import from the category) ask the cashier to check ID, showing the latest birth date allowed. Refusing removes the item. Checked once per sale and recorded on it.
- **Store and printer** (⋮ menu, manager): store name, ABN (checked with the ATO checksum), address, phone, receipt message and logo (printed in black and white). A network ESC/POS printer by IP address (port 9100, 80 or 58 mm paper) with the cash drawer plugged into it, and a test print. Browser preview has no printer.
- **End of day** (⋮ menu, manager): today's takings by tender, opening floats + cash = expected, count the drawer, enter the card machine's settlement total, see over/short for both. Uber Eats / DoorDash and bank transfers are listed apart. Saves, prints and sends to the owner page.

Owner page back office (`/owner`):

- **Products**: search, add and edit (price, cost, member price, GST-free, 18+, low stock level, supplier, on sale). Below-cost prices need a tick. Tills pull changes at their next sync.
- **Offers**: add (by product name or barcode, dates, members only) and end offers.
- **Members**: list with visits and spend over 90 days, search, add.
- **Reports**: by product, category and hour, and a GST summary for the BAS (G1, G3, 1A), for any dates, with CSV download.
- **Orders**: suppliers, purchase orders (draft, filled from what is running low, ordered, received). Receiving adds the stock and updates product costs; short deliveries are entered per line.
- **Sales** page shows each till's end-of-day settlement.

API added: `PUT/GET /v1/members`, `PUT/GET /v1/offers`, `POST /v1/sync/settlements`.

Go-live:

- **Auto-lock**: the till locks after 5 idle minutes (Never, 2, 5 or 10 on Store and printer). Never while a payment is open; the sale and shift stay.
- **Card machine** setting: **Standalone** works with any card machine (cashier keys the amount and taps Approved or Declined); **Practice** is the simulator for training. Connected machines (Linkly, Tyro, Square) plug in here later.
- Owner page **Account**: change email and password. Operator `reset-password` and `change-email` commands.
- Windows and Android test builds (*windows-latest*, *android-latest* releases), nightly encrypted backup workflow, and a go-live checklist in [docs/deploy.md](docs/deploy.md).

Supermarket and bottle shop essentials:

- **Weighed items**: products "sold by weight" are priced per kg and counted in kg. Scanning a scale label (EAN-13 starting 20 to 29: item code, then price or weight, chosen on Store and printer) adds the item at the label's price; typing or tapping the item asks for the weight. Member prices and offers scale weighed items down.
- **Cartons and singles**: a product can be a pack of another (carton of 24). Selling a carton takes 24 singles out of stock; deliveries can be received in cartons at the carton cost.
- **Multi-buy deals**: "2 for $5" or "any 6 beers for $30" across any mix of products, made on the owner page. Sets use the dearest items first and are raised to cover cost. The sale records each line at whole-cent prices so refunds and reports stay right.
- **Cost changes**: receiving at a new cost shows the margin before and after and offers a price that keeps the old margin (rounded up to end in 9c). The owner page lists every cost change with a suggested price.
- **Shelf labels** (owner page): A4 sheets of 21 labels (Avery L7160 size) with price, per-kg or pack price, member price and an EAN-13 barcode, filtered by what changed recently.
- **Accounting export** (owner page, Reports): one journal per day as a Xero manual journal CSV or a debit/credit journal CSV for MYOB, with your account codes.

Inventory dashboard and low stock email:

- **Owner Stock page**: search by name or barcode, filter by category, supplier, running low, out or archived, and sort by need, days left, best sellers or value. Each product shows sales in the last 4 weeks, how many days until it runs out, and a suggested order (2 weeks of sales plus the alert level). Download as CSV.
- **Change stock from the owner page**: receive a delivery (with a new cost if it changed), adjust with a reason (damaged, expired, stolen, found...), count, set the product's own alert level, archive or restore. Every change is a stock movement marked "(owner page)" with the owner's name, and tills get the new level at their next sync. Products are archived, never deleted, so sales history and reports stay right.
- **Daily low stock email**: up to 5 addresses get one email a day at the hour the owner picks (shop time), listing what is out or running low, grouped by supplier, with how many to order. Nothing is sent on a day when nothing is low. Sent through Resend; see "Low stock email" in [docs/deploy.md](docs/deploy.md). SMS and WhatsApp can be added later behind the same Mailer-style interface.

Owner site look: a calm, professional dashboard with Fraunces headings and Plus Jakarta Sans text (served from the API under the SIL Open Font License, in `apps/api/assets/fonts`), navy and gold colours, a side menu on laptops and a top menu on phones, sticky first table column on phones, and subtle fade-in and hover animations that turn off when the device asks for reduced motion.

From a real shop's POS (December 2026):

- **Tyro** card terminals, paired on Store and printer (Android, iPhone and Mac tills). The terminal's questions, like "Signature OK?", show on the card screen.
- **Discount and note on the whole bill**: % or $ off, spread over the items so GST stays right; the note prints on the receipt.
- **Pay later** for regular customers: with a member on the bill, Pay later puts it on their account. They pay it off at any till (⋮ → Pay later account). The owner site lists who owes what.
- **Open drawer (no sale)** from ⋮, with a reason. Every opening is listed on the owner site.
- **Bills** list by day or dates, payment type, bills or refunds, with a reprint button on each bill.
- **Sales report** on the till (⋮ → Sales report, manager): totals, payments, categories, best sellers, staff and hours. Prints on the receipt printer.
- **Sold out** tag on products with nothing on hand (only once the shop keeps stock), **quick edit** of price, cost, margin and stock from the product list, and categories down the side on tablets.

Not yet: signed installers, Linkly and Tyro accreditation.

## Previews on your phone

Every pull request builds the register as a web app and publishes it to Cloudflare Pages. A comment on the PR links to it, for example `https://pr-3.quickpos-register.pages.dev`. Main is at `https://main.quickpos-register.pages.dev`. The preview uses in-memory demo data.

One-time setup: create a free Cloudflare account, make an API token with **Cloudflare Pages: Edit**, and add `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` as repository secrets. Until then the preview job builds but skips the deploy.

## Setup

### Register app (Flutter)

Needs Flutter stable (tested with 3.50, Dart 3.14).

```bash
cd apps/register
flutter pub get
flutter test               # money rules, basket, cash sale, receipt, SQLite, screens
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

Endpoints (all `/v1` data routes need `Authorization: Bearer <till key>`):

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/health` | Database reachable (no key needed) |
| POST | `/v1/auth/register-device` | Owner email + password + till name → a key for that till (no key needed; rate limited) |
| GET | `/owner` | Owner web page: sign in with email + password to see a day's sales, payment types, shifts and tills, and block a till (cookie session, no device key) |
| GET | `/v1/products?since=&q=&limit=` | Products changed since a cursor, for register pull |
| GET | `/v1/products/barcode/:code` | Lookup by barcode |
| PUT | `/v1/products` | Create or update up to 1,000 products (back office, import) |
| POST | `/v1/sync/sales` | Register outbox push. Idempotent on sale id; totals and GST recomputed on the server |
| POST | `/v1/sync/shifts` | Closed shifts from the register. Upsert on shift id |
| POST | `/v1/sync/stock` | Deliveries, adjustments and counts from the register. Idempotent on move id; unknown products refused |
| GET | `/v1/stock` | Stock on hand per product for the till's store |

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
| **M1 Catalogue** | ✅ product list, scan/search, basket with cost/sell/profit, add/edit products, CSV/Excel import. Next: register pulls products from the API |
| M2 Register core | ✅ cash payment with denominations 5c to $100, receipt, save sale + outbox. park/recall ✅ |
| M3 Staff and shifts | ✅ PIN login, roles, clock in/out with float count, blind till count and shift report. Next: auto-lock, manager PIN for overrides, API login |
| M4 Payments | ✅ split payments; card (simulated terminal) with manual confirm on lost connection, MOTO, transfer, Uber Eats/DoorDash. Next: real terminal adapter (Linkly Cloud) for the pilot |
| M5 Sync and reports | ✅ outbox push, product pull, shifts endpoint, offline retry. Next: API login, daily sales report, settlement and day lock |
| M6–M8 | ✅ stock control, offers and member pricing (never below cost), age check, settlement, reports, purchase orders. Next: card terminal, go-live |
