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
  });

  final String name;
  final String abn;
  final String? address;
  final String? phone;
  final String footer;
}

/// Placeholder until store settings come from the back office (M3).
const demoStore = StoreInfo(
  name: 'QuickPOS Demo Store',
  abn: '12 345 678 901',
  address: '1 Example St, Sydney NSW 2000',
  phone: '02 9000 0000',
);
