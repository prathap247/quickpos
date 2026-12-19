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
    this.reorderAt,
    this.ageRestricted = false,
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

  /// Low stock alert at this many or fewer. Null uses the store default.
  final int? reorderAt;

  /// Alcohol and tobacco: the cashier confirms the customer is 18 or over.
  final bool ageRestricted;

  /// Shape of PUT /v1/products (apps/api/src/routes/products.ts).
  Map<String, Object?> toSyncJson() => {
        'id': id,
        'name': name,
        'category': category,
        'priceCents': priceCents,
        'costCents': costCents,
        'memberPriceCents': memberPriceCents,
        'gstFree': gstFree,
        'barcodes': barcodes,
        'active': true,
        'reorderAt': reorderAt,
        'ageRestricted': ageRestricted,
      };

  /// A product from GET /v1/products.
  factory Product.fromApi(Map<String, dynamic> j) => Product(
        id: j['id'] as String,
        name: j['name'] as String,
        priceCents: j['priceCents'] as int,
        costCents: j['costCents'] as int,
        memberPriceCents: j['memberPriceCents'] as int?,
        gstFree: j['gstFree'] as bool? ?? false,
        category: j['category'] as String?,
        barcodes: [for (final b in (j['barcodes'] as List? ?? const [])) b as String],
        updatedAt: j['updatedAt'] == null ? null : DateTime.parse(j['updatedAt'] as String),
        reorderAt: j['reorderAt'] as int?,
        ageRestricted: j['ageRestricted'] as bool? ?? false,
      );

  Product copyWith({
    String? name,
    List<String>? barcodes,
    int? priceCents,
    int? costCents,
    bool? gstFree,
    String? category,
    int? Function()? reorderAt,
    bool? ageRestricted,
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
        reorderAt: reorderAt == null ? this.reorderAt : reorderAt(),
        ageRestricted: ageRestricted ?? this.ageRestricted,
      );
}
