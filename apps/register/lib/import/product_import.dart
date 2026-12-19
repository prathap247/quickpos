import 'dart:convert';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:excel/excel.dart';

import '../core/money.dart';
import '../data/product_repository.dart';
import '../domain/product.dart';

/// Product fields an import file can fill.
enum ImportField {
  name('Product name'),
  barcode('Barcode'),
  cost('Cost (ex GST)'),
  price('Sell price (inc GST)'),
  memberPrice('Member price'),
  gst('GST'),
  category('Category');

  const ImportField(this.label);
  final String label;
}

/// Header words that suggest each field. Lower case, matched as substrings.
const _synonyms = <ImportField, List<String>>{
  ImportField.memberPrice: ['member'],
  ImportField.cost: ['cost', 'buy', 'wholesale', 'supplier price'],
  ImportField.price: ['sell', 'retail', 'rrp', 'shelf', 'sale price', 'price'],
  ImportField.barcode: ['barcode', 'ean', 'upc', 'gtin', 'apn', 'plu', 'code'],
  ImportField.gst: ['gst', 'tax'],
  ImportField.category: ['category', 'department', 'dept', 'group', 'type'],
  ImportField.name: ['name', 'description', 'product', 'item', 'title'],
};

/// Reads the first sheet of an .xlsx file, or a .csv file (comma, semicolon
/// or tab separated, UTF-8 or Latin-1), into rows of trimmed text.
List<List<String>> readTable(String fileName, Uint8List bytes) {
  final lower = fileName.toLowerCase();
  if (lower.endsWith('.xlsx')) {
    final book = Excel.decodeBytes(bytes);
    if (book.tables.isEmpty) return [];
    final sheet = book.tables.values.first;
    return [
      for (final row in sheet.rows) [for (final cell in row) _cellText(cell?.value)]
    ];
  }
  if (lower.endsWith('.xls')) {
    throw const FormatException('Old .xls files are not supported. Save the file as .xlsx or .csv and try again.');
  }
  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    text = latin1.decode(bytes);
  }
  if (text.startsWith('﻿')) text = text.substring(1);
  final rows = Csv().decode(text);
  return [for (final r in rows) [for (final c in r) '$c'.trim()]];
}

String _cellText(CellValue? v) => switch (v) {
      null => '',
      TextCellValue() => v.value.toString().trim(),
      IntCellValue() => v.value.toString(),
      DoubleCellValue() => _doubleText(v.value),
      BoolCellValue() => v.value ? 'yes' : 'no',
      FormulaCellValue() => '',
      _ => v.toString().trim(),
    };

/// Spreadsheet numbers arrive as doubles. Barcodes must keep every digit,
/// prices need at most 2 decimals.
String _doubleText(double d) {
  if (d == d.roundToDouble() && d.abs() < 1e15) return d.toStringAsFixed(0);
  return d.toStringAsFixed(2);
}

/// Which column holds which field. Null means not in the file.
class ColumnMapping {
  ColumnMapping(this.columns);
  final Map<ImportField, int?> columns;

  int? operator [](ImportField f) => columns[f];

  ColumnMapping withField(ImportField f, int? column) =>
      ColumnMapping({...columns, f: column});

  /// Guesses columns from the header row. Each column is used once.
  factory ColumnMapping.detect(List<String> headers) {
    final h = [for (final x in headers) x.toLowerCase().trim()];
    final taken = <int>{};
    final out = <ImportField, int?>{};
    for (final entry in _synonyms.entries) {
      int? found;
      for (final word in entry.value) {
        for (var i = 0; i < h.length && found == null; i++) {
          if (!taken.contains(i) && h[i].isNotEmpty && h[i].contains(word)) found = i;
        }
        if (found != null) break;
      }
      if (found != null) taken.add(found);
      out[entry.key] = found;
    }
    return ColumnMapping(out);
  }

  bool get hasRequired => this[ImportField.name] != null && this[ImportField.price] != null;
}

enum RowAction { create, update, skip }

class ImportRow {
  ImportRow(this.line, this.action, this.product, this.errors, this.warnings);

  /// Line number in the file, counting the header as line 1.
  final int line;
  final RowAction action;
  final Product? product;
  final List<String> errors;
  final List<String> warnings;
}

class ImportPlan {
  ImportPlan(this.rows);
  final List<ImportRow> rows;

  Iterable<ImportRow> get valid => rows.where((r) => r.action != RowAction.skip);
  int get creates => rows.where((r) => r.action == RowAction.create).length;
  int get updates => rows.where((r) => r.action == RowAction.update).length;
  int get skipped => rows.where((r) => r.action == RowAction.skip).length;
  int get warnings => rows.where((r) => r.warnings.isNotEmpty).length;
}

/// Checks every row before anything is saved. Rows with errors are skipped;
/// rows with warnings are imported but listed so staff can check them.
class ProductImporter {
  ProductImporter(this.repo, {required this.newId});
  final ProductRepository repo;
  final String Function() newId;

  Future<ImportPlan> plan(List<List<String>> table, ColumnMapping map) async {
    final out = <ImportRow>[];
    final seenBarcodes = <String, int>{};
    final seenNames = <String, int>{};
    String cell(List<String> row, ImportField f) {
      final i = map[f];
      return i == null || i >= row.length ? '' : row[i].trim();
    }

    final gstCol = map[ImportField.gst];
    final header = table.isEmpty ? const <String>[] : table.first;
    final gstHeader = gstCol != null && gstCol < header.length ? header[gstCol].toLowerCase() : '';
    final gstColumnMeansFree = gstHeader.contains('free') || gstHeader.contains('exempt');

    for (var r = 1; r < table.length; r++) {
      final row = table[r];
      if (row.every((c) => c.trim().isEmpty)) continue;
      final line = r + 1;
      final errors = <String>[];
      final warnings = <String>[];

      final name = cell(row, ImportField.name);
      if (name.isEmpty) errors.add('No product name');

      final priceText = cell(row, ImportField.price);
      final price = _money(priceText);
      if (priceText.isEmpty) {
        errors.add('No sell price');
      } else if (price == null) {
        errors.add('Sell price "$priceText" is not an amount');
      }

      final costText = cell(row, ImportField.cost);
      var cost = _money(costText);
      if (costText.isEmpty) {
        warnings.add('No cost price: profit will show as 100%');
        cost = 0;
      } else if (cost == null) {
        errors.add('Cost "$costText" is not an amount');
      }

      final memberText = cell(row, ImportField.memberPrice);
      final member = memberText.isEmpty ? null : _money(memberText);
      if (memberText.isNotEmpty && member == null) {
        warnings.add('Member price "$memberText" ignored: not an amount');
      }

      final gstFree = _gstFree(cell(row, ImportField.gst), columnMeansFree: gstColumnMeansFree);

      final barcode = cell(row, ImportField.barcode).replaceAll(' ', '');
      if (barcode.isEmpty) {
        warnings.add('No barcode: find it by name, or add one later');
      } else if (!RegExp(r'^[0-9A-Za-z-]{3,32}$').hasMatch(barcode)) {
        errors.add('Barcode "$barcode" has unexpected characters');
      } else if (seenBarcodes.containsKey(barcode)) {
        errors.add('Barcode $barcode is already on line ${seenBarcodes[barcode]}');
      }

      if (price != null && cost != null && cost > 0 &&
          isBelowCost(priceCents: price, costCents: cost, gstFree: gstFree)) {
        warnings.add('Sells below cost');
      }
      if (member != null && cost != null && cost > 0 &&
          isBelowCost(priceCents: member, costCents: cost, gstFree: gstFree)) {
        warnings.add('Member price is below cost');
      }

      // Without a barcode the name is the only way to match: the same name
      // twice in one file would make two products.
      final nameKey = name.trim().toLowerCase();
      if (barcode.isEmpty && nameKey.isNotEmpty && seenNames.containsKey(nameKey)) {
        errors.add('"$name" is already on line ${seenNames[nameKey]} and neither has a barcode');
      }

      if (errors.isNotEmpty) {
        out.add(ImportRow(line, RowAction.skip, null, errors, warnings));
        continue;
      }
      if (barcode.isNotEmpty) seenBarcodes[barcode] = line;
      if (nameKey.isNotEmpty) seenNames.putIfAbsent(nameKey, () => line);

      // Match an existing product by barcode, or else by exact name, so
      // importing the same file twice updates rather than duplicates.
      var existing = barcode.isEmpty ? null : await repo.findByBarcode(barcode);
      if (existing == null && barcode.isEmpty) {
        existing = (await repo.search(name, limit: 50)).where((p) => p.name.trim().toLowerCase() == nameKey).firstOrNull;
      }
      final category = cell(row, ImportField.category);
      final fresh = Product(
        id: existing?.id ?? newId(),
        name: name,
        barcodes: {
          ...?existing?.barcodes,
          if (barcode.isNotEmpty) barcode,
        }.toList(),
        priceCents: price!,
        costCents: cost!,
        memberPriceCents: member,
        gstFree: gstFree,
        category: category.isEmpty ? existing?.category : category,
        reorderAt: existing?.reorderAt,
        ageRestricted: existing?.ageRestricted ?? looksAgeRestricted(category),
      );
      // An update keeps what the file has no column for: sold by weight,
      // packs and the alert level.
      final product = existing == null
          ? fresh
          : Product(
              id: fresh.id,
              name: fresh.name,
              barcodes: fresh.barcodes,
              priceCents: fresh.priceCents,
              costCents: fresh.costCents,
              memberPriceCents: map[ImportField.memberPrice] == null ? existing.memberPriceCents : fresh.memberPriceCents,
              gstFree: fresh.gstFree,
              category: fresh.category,
              reorderAt: existing.reorderAt,
              ageRestricted: existing.ageRestricted,
              soldByWeight: existing.soldByWeight,
              packOfId: existing.packOfId,
              packUnits: existing.packUnits,
            );
      out.add(ImportRow(line, existing == null ? RowAction.create : RowAction.update,
          product, errors, warnings));
    }
    return ImportPlan(out);
  }

  Future<int> apply(ImportPlan plan) async {
    final products = [for (final r in plan.valid) r.product!];
    await repo.upsertAll(products);
    return products.length;
  }

  /// Like [parseDollars], but also reads a decimal comma ("4,50") that some
  /// spreadsheets export. "1,000" stays one thousand.
  static int? _money(String text) {
    final t = text.trim().replaceAll(' ', '');
    final comma = RegExp(r'^\$?(\d+),(\d{1,2})$').firstMatch(t);
    if (comma != null) return parseDollars('${comma.group(1)}.${comma.group(2)}');
    return parseDollars(t);
  }

  /// A GST column may say whether GST applies ("Yes", "10%", "GST") or,
  /// when its header mentions "free" or "exempt", whether it does not.
  static bool _gstFree(String value, {required bool columnMeansFree}) {
    final v = value.toLowerCase().trim();
    if (v.isEmpty) return false; // most goods carry GST
    const yes = {'y', 'yes', 'true', '1', 'gst', '10', '10%', 'taxable', 'tax'};
    const no = {'n', 'no', 'false', '0', '0%', 'free', 'gst free', 'gst-free', 'exempt', 'nil'};
    final saysYes = yes.contains(v);
    final saysNo = no.contains(v);
    if (v.contains('free') || v.contains('exempt')) return true;
    if (columnMeansFree) return saysYes && v != 'gst' && v != '10%' && v != '10';
    return saysNo;
  }
}

/// New products in these categories ask for an 18+ check at the till.
bool looksAgeRestricted(String category) =>
    RegExp(r'liquor|alcohol|beer|wine|spirit|tobacco|cigar|vape', caseSensitive: false).hasMatch(category);
