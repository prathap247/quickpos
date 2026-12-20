import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' as mobile;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Local SQLite database for the register. The register keeps its own copy
/// of the catalogue and saves every sale here first, so it keeps selling
/// when the internet drops. Shapes mirror the API's PostgreSQL schema.
class LocalDb {
  static const version = 14;

  /// Ordered migrations. Never edit one that has shipped; add a new entry.
  static const List<List<String>> migrations = [
    [
      '''CREATE TABLE products (
           id TEXT PRIMARY KEY,
           name TEXT NOT NULL,
           price_cents INTEGER NOT NULL CHECK (price_cents >= 0),
           cost_cents INTEGER NOT NULL CHECK (cost_cents >= 0),
           member_price_cents INTEGER CHECK (member_price_cents >= 0),
           gst_free INTEGER NOT NULL DEFAULT 0,
           category TEXT,
           active INTEGER NOT NULL DEFAULT 1,
           updated_at TEXT NOT NULL
         )''',
      'CREATE INDEX products_name ON products(name COLLATE NOCASE)',
      '''CREATE TABLE barcodes (
           code TEXT PRIMARY KEY,
           product_id TEXT NOT NULL REFERENCES products(id)
         )''',
      'CREATE INDEX barcodes_product ON barcodes(product_id)',
      // Sales and the outbox are created now so the schema matches the
      // API from day one; M2 fills them in.
      '''CREATE TABLE sales (
           id TEXT PRIMARY KEY,
           status TEXT NOT NULL,
           total_cents INTEGER NOT NULL,
           gst_cents INTEGER NOT NULL,
           rounding_cents INTEGER NOT NULL DEFAULT 0,
           created_at TEXT NOT NULL
         )''',
      '''CREATE TABLE sale_lines (
           id TEXT PRIMARY KEY,
           sale_id TEXT NOT NULL REFERENCES sales(id),
           product_id TEXT NOT NULL,
           name TEXT NOT NULL,
           quantity INTEGER NOT NULL,
           unit_price_cents INTEGER NOT NULL,
           shelf_price_cents INTEGER NOT NULL,
           cost_cents INTEGER NOT NULL,
           gst_free INTEGER NOT NULL
         )''',
      '''CREATE TABLE outbox (
           seq INTEGER PRIMARY KEY AUTOINCREMENT,
           kind TEXT NOT NULL,
           payload TEXT NOT NULL,
           created_at TEXT NOT NULL,
           sent_at TEXT
         )''',
    ],
    // v2 (M2): cash sales. Payments, receipt numbers and register settings.
    [
      'ALTER TABLE sales ADD COLUMN number INTEGER',
      'ALTER TABLE sales ADD COLUMN register_id TEXT',
      'ALTER TABLE sales ADD COLUMN shift_id TEXT',
      'CREATE INDEX sales_created ON sales(created_at)',
      'CREATE INDEX sale_lines_sale ON sale_lines(sale_id)',
      '''CREATE TABLE payments (
           id TEXT PRIMARY KEY,
           sale_id TEXT NOT NULL REFERENCES sales(id),
           tender TEXT NOT NULL,
           amount_cents INTEGER NOT NULL,
           tendered_cents INTEGER,
           change_cents INTEGER NOT NULL DEFAULT 0,
           in_drawer INTEGER NOT NULL,
           reference TEXT
         )''',
      'CREATE INDEX payments_sale ON payments(sale_id)',
      '''CREATE TABLE settings (
           key TEXT PRIMARY KEY,
           value TEXT NOT NULL
         )''',
    ],
    // v3 (M3): staff and shifts.
    [
      '''CREATE TABLE staff (
           id TEXT PRIMARY KEY,
           name TEXT NOT NULL,
           role TEXT NOT NULL,
           pin_salt TEXT NOT NULL,
           pin_hash TEXT NOT NULL,
           active INTEGER NOT NULL DEFAULT 1
         )''',
      '''CREATE TABLE shifts (
           id TEXT PRIMARY KEY,
           staff_id TEXT NOT NULL,
           staff_name TEXT NOT NULL,
           register_id TEXT NOT NULL,
           opened_at TEXT NOT NULL,
           opening_counts TEXT,
           float_cents INTEGER NOT NULL,
           closed_at TEXT,
           closing_counts TEXT,
           counted_cents INTEGER,
           expected_cents INTEGER,
           note TEXT
         )''',
      'CREATE INDEX shifts_register_open ON shifts(register_id, closed_at)',
      'CREATE INDEX sales_shift ON sales(shift_id)',
    ],
    // v4 (M4): card, transfer and delivery tenders.
    [
      'ALTER TABLE payments ADD COLUMN card_label TEXT',
      'ALTER TABLE payments ADD COLUMN moto INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE payments ADD COLUMN confirmed_manually INTEGER NOT NULL DEFAULT 0',
    ],
    // v5: refunds point at the sale and lines they return.
    [
      'ALTER TABLE sales ADD COLUMN original_sale_id TEXT',
      'ALTER TABLE sales ADD COLUMN approved_by TEXT',
      'ALTER TABLE sale_lines ADD COLUMN original_line_id TEXT',
      'CREATE INDEX sales_original ON sales(original_sale_id)',
      'CREATE INDEX sales_number ON sales(number)',
    ],
    // v6: sync. A row the API refuses is parked with its error so it never
    // blocks the rows behind it.
    [
      'ALTER TABLE outbox ADD COLUMN error TEXT',
      'ALTER TABLE outbox ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0',
      'CREATE INDEX outbox_pending ON outbox(sent_at, error, seq)',
    ],
    // v7: inventory. Every sale, refund, delivery, adjustment and count is a
    // stock move. On hand = the server's last level + moves it has not had
    // yet (synced 0 = not sent, 2 = sent but not in the pulled levels yet),
    // so the till stays right offline and across tills.
    [
      '''CREATE TABLE stock_moves (
           id TEXT PRIMARY KEY,
           product_id TEXT NOT NULL,
           quantity INTEGER NOT NULL,
           reason TEXT NOT NULL,
           ref_id TEXT,
           note TEXT,
           staff_name TEXT,
           unit_cost_cents INTEGER,
           created_at TEXT NOT NULL,
           synced INTEGER NOT NULL DEFAULT 0
         )''',
      'CREATE INDEX stock_moves_product ON stock_moves(product_id, synced)',
      'CREATE INDEX stock_moves_ref ON stock_moves(ref_id)',
      'CREATE INDEX stock_moves_created ON stock_moves(created_at)',
      '''CREATE TABLE stock_levels (
           product_id TEXT PRIMARY KEY,
           on_hand INTEGER NOT NULL
         )''',
    ],
    // v8: low stock alert level per product (null = store default).
    [
      'ALTER TABLE products ADD COLUMN reorder_at INTEGER',
    ],
    // v9: members, offers, age check, parked sales, end-of-day settlement.
    [
      'ALTER TABLE products ADD COLUMN age_restricted INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE sales ADD COLUMN member_id TEXT',
      'ALTER TABLE sales ADD COLUMN member_name TEXT',
      'ALTER TABLE sales ADD COLUMN age_verified INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE sale_lines ADD COLUMN price_note TEXT',
      '''CREATE TABLE members (
           id TEXT PRIMARY KEY,
           name TEXT NOT NULL,
           phone_digits TEXT,
           phone TEXT,
           email TEXT,
           card_code TEXT,
           active INTEGER NOT NULL DEFAULT 1,
           updated_at TEXT NOT NULL
         )''',
      'CREATE INDEX members_phone ON members(phone_digits)',
      'CREATE INDEX members_card ON members(card_code)',
      'CREATE INDEX members_name ON members(name COLLATE NOCASE)',
      '''CREATE TABLE offers (
           id TEXT PRIMARY KEY,
           product_id TEXT NOT NULL,
           price_cents INTEGER NOT NULL,
           label TEXT NOT NULL,
           members_only INTEGER NOT NULL DEFAULT 0,
           starts_at TEXT,
           ends_at TEXT,
           active INTEGER NOT NULL DEFAULT 1,
           updated_at TEXT NOT NULL
         )''',
      'CREATE INDEX offers_product ON offers(product_id)',
      '''CREATE TABLE parked_sales (
           id TEXT PRIMARY KEY,
           label TEXT,
           staff_name TEXT,
           payload TEXT NOT NULL,
           created_at TEXT NOT NULL
         )''',
      '''CREATE TABLE settlements (
           id TEXT PRIMARY KEY,
           trading_day TEXT NOT NULL,
           payload TEXT NOT NULL,
           created_at TEXT NOT NULL
         )''',
    ],
    // v10: weighed items, packs of singles, multi-buy deals.
    [
      'ALTER TABLE products ADD COLUMN sold_by_weight INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE products ADD COLUMN pack_of TEXT',
      'ALTER TABLE products ADD COLUMN pack_units INTEGER',
      'ALTER TABLE sale_lines ADD COLUMN weight_grams INTEGER',
      'ALTER TABLE sale_lines ADD COLUMN stock_product_id TEXT',
      'ALTER TABLE sale_lines ADD COLUMN stock_quantity INTEGER',
      'ALTER TABLE offers ADD COLUMN buy_quantity INTEGER NOT NULL DEFAULT 1',
      "ALTER TABLE offers ADD COLUMN product_ids TEXT NOT NULL DEFAULT '[]'",
    ],
    // v11: member discount %, offers that stay off the receipt.
    [
      'ALTER TABLE members ADD COLUMN discount_bp INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE offers ADD COLUMN show_on_receipt INTEGER NOT NULL DEFAULT 0',
    ],
    // v12: department keys, gift cards, EFTPOS cash out, how age was
    // checked, receipt links.
    [
      'ALTER TABLE products ADD COLUMN open_price INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE sale_lines ADD COLUMN gift_card_code TEXT',
      'ALTER TABLE payments ADD COLUMN cash_out INTEGER NOT NULL DEFAULT 0',
      'ALTER TABLE sales ADD COLUMN age_check TEXT',
      'ALTER TABLE sales ADD COLUMN receipt_key TEXT',
    ],
    // v13: a note and a discount on the whole bill; who served (for the
    // till's sales report).
    [
      'ALTER TABLE sales ADD COLUMN staff_name TEXT',
      'ALTER TABLE sales ADD COLUMN note TEXT',
      'ALTER TABLE sales ADD COLUMN discount_cents INTEGER NOT NULL DEFAULT 0',
    ],
    // v14: the till's lane number on each bill (01-000123).
    [
      'ALTER TABLE sales ADD COLUMN lane INTEGER NOT NULL DEFAULT 0',
    ],
  ];

  static Future<void> _migrate(Database db, int from, int to) async {
    for (var v = from; v < to; v++) {
      final batch = db.batch();
      for (final sql in migrations[v]) {
        batch.execute(sql);
      }
      await batch.commit(noResult: true);
    }
  }

  static final _options = OpenDatabaseOptions(
    version: version,
    onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
    onCreate: (db, v) => _migrate(db, 0, v),
    onUpgrade: (db, from, to) => _migrate(db, from, to),
  );

  /// Opens the on-device database. Android, iOS and macOS use the platform
  /// plugin (on macOS it keeps the file in the app's sandboxed support
  /// folder); Windows and Linux use the FFI build of SQLite.
  static Future<Database> open({String name = 'quickpos.db'}) async {
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      final dir = await mobile.getDatabasesPath();
      return mobile.databaseFactory
          .openDatabase(p.join(dir, name), options: _options);
    }
    sqfliteFfiInit();
    final dir = await databaseFactoryFfi.getDatabasesPath();
    return databaseFactoryFfi.openDatabase(p.join(dir, name),
        options: _options);
  }

  /// In-memory database for tests. Each call gets its own empty database.
  static Future<Database> openInMemory() {
    sqfliteFfiInit();
    return databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: version,
          singleInstance: false,
          onConfigure: _options.onConfigure,
          onCreate: _options.onCreate,
          onUpgrade: _options.onUpgrade,
        ));
  }
}
