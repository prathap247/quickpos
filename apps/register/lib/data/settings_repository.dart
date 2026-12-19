import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../domain/store.dart';

/// Store details and printer set-up kept on this till.
/// Setting key: 'pay' opens the cash drawer when Pay is tapped; anything
/// else opens it when a sale with cash completes.
const drawerOnPaySetting = 'drawer_open_on';

/// Setting key: 'always' prints every receipt; anything else prints one
/// only when the cashier taps Print receipt.
const printReceiptsSetting = 'print_receipts';

abstract class SettingsRepository {
  Future<String?> get(String key);
  Future<void> set(String key, String? value);

  Future<StoreInfo?> store() async {
    final s = await get('store_info');
    return s == null ? null : StoreInfo.fromJson(s);
  }

  Future<void> saveStore(StoreInfo s) => set('store_info', s.toJson());

  Future<PrinterSettings> printer() async => PrinterSettings.fromJson(await get('printer'));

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
