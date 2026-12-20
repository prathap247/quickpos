import 'dart:convert';
import 'dart:typed_data';

/// Shop details printed on every receipt. A receipt that shows these, the
/// words "Tax invoice", the date, the items and the GST counts as a tax
/// invoice for sales under $1,000 (ATO rules).
class StoreInfo {
  const StoreInfo({
    required this.name,
    required this.abn,
    this.address,
    this.phone,
    this.footer = 'Thank you for shopping with us',
    this.logoPng,
  });

  final String name;
  final String abn;
  final String? address;
  final String? phone;
  final String footer;

  /// Printed at the top of the receipt. PNG or JPEG bytes, kept small.
  final Uint8List? logoPng;

  StoreInfo copyWith({
    String? name,
    String? abn,
    String? Function()? address,
    String? Function()? phone,
    String? footer,
    Uint8List? Function()? logoPng,
  }) =>
      StoreInfo(
        name: name ?? this.name,
        abn: abn ?? this.abn,
        address: address == null ? this.address : address(),
        phone: phone == null ? this.phone : phone(),
        footer: footer ?? this.footer,
        logoPng: logoPng == null ? this.logoPng : logoPng(),
      );

  String toJson() => jsonEncode({
        'name': name,
        'abn': abn,
        'address': address,
        'phone': phone,
        'footer': footer,
        'logo': logoPng == null ? null : base64Encode(logoPng!),
      });

  static StoreInfo fromJson(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    return StoreInfo(
      name: j['name'] as String,
      abn: j['abn'] as String,
      address: j['address'] as String?,
      phone: j['phone'] as String?,
      footer: j['footer'] as String? ?? 'Thank you for shopping with us',
      logoPng: j['logo'] == null ? null : base64Decode(j['logo'] as String),
    );
  }
}

/// Shown until the owner fills in the store details on the till.
const demoStore = StoreInfo(
  name: 'QuickPOS Demo Store',
  abn: '51 824 753 556',
  address: '1 Example St, Sydney NSW 2000',
  phone: '02 9000 0000',
);

/// An ABN is 11 digits with a checksum (ATO algorithm): subtract 1 from the
/// first digit, weight, and the sum must divide by 89.
bool validAbn(String abn) {
  final d = abn.replaceAll(RegExp(r'\s'), '');
  if (!RegExp(r'^[0-9]{11}$').hasMatch(d)) return false;
  const weights = [10, 1, 3, 5, 7, 9, 11, 13, 15, 17, 19];
  var sum = 0;
  for (var i = 0; i < 11; i++) {
    final n = int.parse(d[i]) - (i == 0 ? 1 : 0);
    sum += n * weights[i];
  }
  return sum % 89 == 0;
}

/// How this till reaches its receipt printer. Network (LAN/Wi-Fi) ESC/POS
/// printers listen on port 9100; the cash drawer plugs into the printer.
class PrinterSettings {
  const PrinterSettings({this.host, this.port = 9100, this.columns = 42, this.openDrawer = true});

  /// IP address or name of the printer. Null: no printer (receipts are
  /// shown on screen only).
  final String? host;
  final int port;

  /// 42 for 80 mm paper, 32 for 58 mm.
  final int columns;

  /// Kick the drawer through the printer on cash sales.
  final bool openDrawer;

  bool get configured => host != null && host!.isNotEmpty;

  String toJson() => jsonEncode({'host': host, 'port': port, 'columns': columns, 'openDrawer': openDrawer});

  static PrinterSettings fromJson(String? s) {
    if (s == null) return const PrinterSettings();
    final j = jsonDecode(s) as Map<String, dynamic>;
    return PrinterSettings(
      host: j['host'] as String?,
      port: j['port'] as int? ?? 9100,
      columns: j['columns'] as int? ?? 42,
      openDrawer: j['openDrawer'] as bool? ?? true,
    );
  }
}
