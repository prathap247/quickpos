import 'dart:developer' as dev;

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/store.dart';

/// Store details and printer set-up kept on this till.
/// Setting key: 'pay' opens the cash drawer when Pay is tapped; anything
/// else opens it when a sale with cash completes.
const drawerOnPaySetting = 'drawer_open_on';

/// Setting key: 'always' prints every receipt; anything else prints one
/// only when the cashier taps Print receipt.
const printReceiptsSetting = 'print_receipts';

/// Setting key: most EFTPOS cash out per card payment, in cents; 0 is off.
const cashOutMaxSetting = 'cash_out_max';
const defaultCashOutMax = 20000;

/// Setting key: the Linkly pairing (LinklySettings JSON).
const linklySetting = 'linkly';

/// Tyro terminal set-up (JSON, see TyroSettings).
const tyroSetting = 'tyro';

/// Setting key: 'on' serves the customer display on this till's network.
const customerDisplaySetting = 'customer_display';

abstract class SettingsRepository {
  Future<String?> get(String key);
  Future<void> set(String key, String? value);

  /// Null when not set, or when the saved value cannot be read: a damaged
  /// setting must not stop the till from starting.
  Future<StoreInfo?> store() async {
    final s = await get('store_info');
    if (s == null) return null;
    try {
      return StoreInfo.fromJson(s);
    } catch (e, st) {
      dev.log('store details could not be read', error: e, stackTrace: st, name: 'quickpos');
      return null;
    }
  }

  Future<void> saveStore(StoreInfo s) => set('store_info', s.toJson());

  /// The saved printer, or no printer if the setting cannot be read.
  Future<PrinterSettings> printer() async {
    final s = await get('printer');
    try {
      return PrinterSettings.fromJson(s);
    } catch (e, st) {
      dev.log('printer setting could not be read', error: e, stackTrace: st, name: 'quickpos');
      return const PrinterSettings();
    }
  }

  Future<void> savePrinter(PrinterSettings p) => set('printer', p.toJson());
}

class MemorySettingsRepository extends SettingsRepository {
  final values = <String, String>{};

  @override
  Future<String?> get(String key) async => values[key];

  @override
  Future<void> set(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

class SqliteSettingsRepository extends SettingsRepository {
  SqliteSettingsRepository(this._db);
  final Database _db;

  @override
  Future<String?> get(String key) async {
    final r = await _db.query('settings', where: 'key = ?', whereArgs: [key]);
    return r.isEmpty ? null : r.first['value'] as String;
  }

  @override
  Future<void> set(String key, String? value) async => value == null
      ? await _db.delete('settings', where: 'key = ?', whereArgs: [key])
      : await _db.insert('settings', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
}
