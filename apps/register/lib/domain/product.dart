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
    this.soldByWeight = false,
    this.packOfId,
    this.packUnits,
    this.openPrice = false,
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

  /// Sold by weight: [priceCents], [costCents] and [memberPriceCents] are per
  /// kg and stock is counted in grams.
  final bool soldByWeight;

  /// A pack (carton, six-pack) of another product: selling one takes
  /// [packUnits] of [packOfId] out of stock.
  final String? packOfId;
  final int? packUnits;

  /// A department key ("Fruit & veg", "Deli", "Bag"): the cashier types
  /// the price at the till. No stock is kept for it.
  final bool openPrice;

  bool get isPack => packOfId != null && (packUnits ?? 0) >= 2;

  /// The product whose stock this one moves, and how many per item sold.
  String get stockProductId => isPack ? packOfId! : id;
  int get stockUnitsEach => isPack ? packUnits! : 1;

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
        'soldByWeight': soldByWeight,
        'packOf': isPack ? packOfId : null,
        'packUnits': isPack ? packUnits : null,
        'openPrice': openPrice,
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
        soldByWeight: j['soldByWeight'] as bool? ?? false,
        packOfId: j['packOf'] as String?,
        packUnits: j['packUnits'] as int?,
        openPrice: j['openPrice'] as bool? ?? false,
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
    bool? soldByWeight,
    (String?, int?)? pack,
    bool? openPrice,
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
        soldByWeight: soldByWeight ?? this.soldByWeight,
        packOfId: pack == null ? packOfId : pack.$1,
        packUnits: pack == null ? packUnits : pack.$2,
        openPrice: openPrice ?? this.openPrice,
      );
}
