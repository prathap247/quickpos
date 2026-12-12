/// A sellable product. Prices are integer cents.
/// [priceCents] is the shelf price including GST.
/// [costCents] is the supplier cost excluding GST.
class Product {
  const Product({
    required this.id,
    required this.name,
    required this.priceCents,
    required this.costCents,
    this.barcodes = const [],
    this.memberPriceCents,
    this.gstFree = false,
    this.category,
    this.updatedAt,
  });

  final String id;
  final String name;
  final List<String> barcodes;
  final int priceCents;
  final int costCents;
  final int? memberPriceCents;
  final bool gstFree;
  final String? category;
  final DateTime? updatedAt;

  Product copyWith({
    String? name,
    List<String>? barcodes,
    int? priceCents,
    int? costCents,
    bool? gstFree,
    String? category,
  }) =>
      Product(
        id: id,
        name: name ?? this.name,
        barcodes: barcodes ?? this.barcodes,
        priceCents: priceCents ?? this.priceCents,
        costCents: costCents ?? this.costCents,
        memberPriceCents: memberPriceCents,
        gstFree: gstFree ?? this.gstFree,
        category: category ?? this.category,
        updatedAt: updatedAt,
      );
}
