import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../core/money.dart';
import '../domain/product.dart';
import '../domain/stock.dart';
import 'manager_approval.dart';
import 'problems.dart';
import '../import/product_import.dart';
import '../services.dart';
import 'import_screen.dart';
import 'product_edit_screen.dart';
import 'theme.dart';

/// Product list for the back of the shop: search, add, edit, import.
class ProductsScreen extends StatefulWidget {
  const ProductsScreen({super.key, required this.services, this.pick, this.newId});
  final RegisterServices services;
  final PickFile? pick;
  final String Function()? newId;

  @override
  State<ProductsScreen> createState() => _ProductsScreenState();
}

class _ProductsScreenState extends State<ProductsScreen> {
  final _query = TextEditingController();
  List<Product> _items = const [];
  Map<String, int> _onHand = const {};
  late final String Function() _newId = widget.newId ?? const Uuid().v7;

  @override
  void initState() {
    super.initState();
    _refresh();
    widget.services.sync?.serverChanged.addListener(_refresh);
  }

  @override
  void dispose() {
    widget.services.sync?.serverChanged.removeListener(_refresh);
    _query.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final r = await widget.services.products.search(_query.text, limit: 500);
    final stock = await widget.services.stock?.onHand(r.map((p) => p.id)) ?? const <String, int>{};
    if (mounted) {
      setState(() {
        _items = r;
        _onHand = stock;
      });
    }
  }

  Future<void> _edit([Product? p]) async {
    final saved = await Navigator.of(context).push<Product>(MaterialPageRoute(
      builder: (_) => ProductEditScreen(repo: widget.services.products, newId: _newId, product: p),
    ));
    if (saved != null) _refresh();
  }

  /// Price, cost, margin and stock right from the list.
  Future<void> _quickEdit(Product p) async {
    final svc = widget.services;
    final stock = svc.stock;
    final onHand = _onHand[p.id] ?? 0;
    final r = await showDialog<QuickEdit>(
      context: context,
      builder: (_) => QuickEditDialog(product: p, onHand: stock == null || p.soldByWeight || p.isPack ? null : onHand),
    );
    if (r == null || !mounted) return;
    final change = r.onHand == null || stock == null ? 0 : r.onHand! - onHand;
    String? who;
    if (change != 0 && svc.staff != null) {
      final m = await approveByManager(context, repo: svc.staff!, action: 'Change stock of ${p.name} from $onHand to ${r.onHand}');
      if (m == null || !mounted) return;
      who = m.name;
    }
    try {
      if (r.priceCents != p.priceCents || r.costCents != p.costCents) {
        await svc.products.upsertAll([p.copyWith(priceCents: r.priceCents, costCents: r.costCents)]);
      }
      if (change != 0) {
        if (change.abs() > maxStockMove) throw StateError('that is too much for one entry');
        await stock!.record(StockMove(
          id: svc.newId(),
          productId: p.id,
          quantity: change,
          reason: StockReason.stocktake,
          note: 'Quick edit',
          staffName: who,
          createdAt: svc.clock(),
        ));
      }
      svc.sync?.nudge();
    } catch (e) {
      if (mounted) tellCashier('${p.name} was not changed ($e). Try again.', context: context);
    }
    _refresh();
  }

  Future<void> _import() async {
    final n = await Navigator.of(context).push<int>(MaterialPageRoute(
      builder: (_) => ImportScreen(
        importer: ProductImporter(widget.services.products, newId: _newId),
        pick: widget.pick ?? pickWithDialog,
      ),
    ));
    if (n != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Imported $n products')));
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Products'),
        actions: [
          TextButton.icon(
            key: const Key('open-import'),
            onPressed: _import,
            icon: const Icon(Icons.upload_file),
            label: const Text('Import'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add-product'),
        onPressed: () => _edit(),
        icon: const Icon(Icons.add),
        label: const Text('Add product'),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            key: const Key('products-search'),
            controller: _query,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search name or barcode'),
            onChanged: (_) => _refresh(),
          ),
        ),
        Expanded(
          child: LayoutBuilder(builder: (context, c) {
            final table = c.maxWidth >= 700;
            final stock = widget.services.stock != null;
            final t = Theme.of(context).textTheme;
            Widget cell(int flex, Widget w, {bool right = false}) => Expanded(
                flex: flex, child: Align(alignment: right ? Alignment.centerRight : Alignment.centerLeft, child: w));
            Widget head(int flex, String text, {bool right = false}) =>
                cell(flex, Text(text, style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700)), right: right);
            return Column(children: [
              if (table)
                Container(
                  key: const Key('products-header'),
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                  child: Row(children: [
                    head(5, 'Name / barcode'),
                    head(3, 'Category'),
                    head(2, 'Cost', right: true),
                    if (stock) head(2, 'On hand', right: true),
                    head(2, 'Price', right: true),
                    head(2, 'Margin', right: true),
                    const SizedBox(width: 48),
                  ]),
                ),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.only(bottom: 88),
                  itemCount: _items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final p = _items[i];
                    final m = marginBasisPoints(priceCents: p.priceCents, costCents: p.costCents, gstFree: p.gstFree);
                    final marginStyle = TextStyle(color: (m ?? 0) < 0 ? lossColor : profitColor, fontWeight: FontWeight.w600);
                    final name = Text(p.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5));
                    final edit = IconButton(
                      key: Key('quick-edit-${p.id}'),
                      tooltip: 'Quick edit',
                      icon: const Icon(Icons.edit_note),
                      onPressed: () => _quickEdit(p),
                    );
                    final onHand = _onHand[p.id] ?? 0;
                    // Weighed stock is kept in grams.
                    final onHandText = p.soldByWeight ? '${(onHand / 1000).toStringAsFixed(onHand % 1000 == 0 ? 0 : 1)} kg' : '$onHand';
                    if (table) {
                      return InkWell(
                        key: Key('product-row-${p.id}'),
                        onTap: () => _edit(p),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                          child: Row(children: [
                            cell(
                                5,
                                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  name,
                                  Text([if (p.barcodes.isNotEmpty) p.barcodes.first else 'No barcode', if (p.gstFree) 'GST-free'].join(' · '),
                                      style: t.bodySmall),
                                ])),
                            cell(3, Text(p.category ?? '—')),
                            cell(2, Text(formatCents(p.costCents)), right: true),
                            if (stock)
                              cell(2, Text(onHandText, style: TextStyle(color: onHand <= 0 ? lossColor : null)), right: true),
                            cell(2, Text(formatCents(p.priceCents), style: t.titleMedium), right: true),
                            cell(2, Text(formatBasisPoints(m), style: marginStyle), right: true),
                            edit,
                          ]),
                        ),
                      );
                    }
                    return ListTile(
                      key: Key('product-row-${p.id}'),
                      onTap: () => _edit(p),
                      title: name,
                      subtitle: Text([
                        if (p.barcodes.isNotEmpty) p.barcodes.first else 'No barcode',
                        if (p.category != null) p.category!,
                        'Cost ${formatCents(p.costCents)}',
                        if (stock) '$onHandText on hand',
                        if (p.gstFree) 'GST-free',
                      ].join(' · ')),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(formatCents(p.priceCents), style: t.titleMedium),
                            Text(formatBasisPoints(m), style: marginStyle),
                          ],
                        ),
                        edit,
                      ]),
                    );
                  },
                ),
              ),
            ]);
          }),
        ),
      ]),
    );
  }
}

/// What the quick edit dialog saved. [onHand] is null when stock was not shown.
class QuickEdit {
  const QuickEdit(this.priceCents, this.costCents, this.onHand);
  final int priceCents;
  final int costCents;
  final int? onHand;
}

/// Sell price, cost and margin (typing a margin works out the price), and
/// the count on hand.
class QuickEditDialog extends StatefulWidget {
  const QuickEditDialog({super.key, required this.product, this.onHand});
  final Product product;
  final int? onHand;

  @override
  State<QuickEditDialog> createState() => _QuickEditDialogState();
}

class _QuickEditDialogState extends State<QuickEditDialog> {
  static String _plain(int c) => (c / 100).toStringAsFixed(2);
  late final _price = TextEditingController(text: _plain(widget.product.priceCents));
  late final _cost = TextEditingController(text: _plain(widget.product.costCents));
  late final _margin = TextEditingController(text: _marginText());
  late final _stock = TextEditingController(text: widget.onHand?.toString() ?? '');
  String? _error;

  String _marginText() {
    final m = marginBasisPoints(
        priceCents: parseDollars(_price.text) ?? 0, costCents: parseDollars(_cost.text) ?? 0, gstFree: widget.product.gstFree);
    return m == null ? '' : (m / 100).toStringAsFixed(1);
  }

  @override
  void dispose() {
    for (final c in [_price, _cost, _margin, _stock]) {
      c.dispose();
    }
    super.dispose();
  }

  /// A margin typed in: the sell price (GST included) that gives it.
  void _fromMargin(String v) {
    final m = double.tryParse(v.trim());
    final cost = parseDollars(_cost.text);
    if (m == null || cost == null || m >= 100 || m < -100) return;
    final exSell = cost / (1 - m / 100);
    final price = (widget.product.gstFree ? exSell : exSell * 1.1).round();
    setState(() => _price.text = _plain(price));
  }

  void _save() {
    final price = parseDollars(_price.text);
    final cost = parseDollars(_cost.text);
    final onHand = widget.onHand == null ? null : int.tryParse(_stock.text.trim());
    if (price == null || price < 0 || cost == null || cost < 0) {
      setState(() => _error = 'Check the price and cost');
      return;
    }
    if (widget.onHand != null && onHand == null) {
      setState(() => _error = 'Type the number on hand');
      return;
    }
    Navigator.pop(context, QuickEdit(price, cost, onHand));
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final below = isBelowCost(priceCents: parseDollars(_price.text) ?? 0, costCents: parseDollars(_cost.text) ?? 0, gstFree: p.gstFree);
    return AlertDialog(
      title: Text(p.name),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(
              child: TextField(
                key: const Key('quick-price'),
                controller: _price,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Sell price', prefixText: '\$ '),
                onChanged: (_) => setState(() => _margin.text = _marginText()),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                key: const Key('quick-margin'),
                controller: _margin,
                keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                decoration: const InputDecoration(labelText: 'Margin', suffixText: '%'),
                onChanged: _fromMargin,
              ),
            ),
          ]),
          TextField(
            key: const Key('quick-cost'),
            controller: _cost,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Cost (ex GST)', prefixText: '\$ '),
            onChanged: (_) => setState(() => _margin.text = _marginText()),
          ),
          if (widget.onHand != null)
            TextField(
              key: const Key('quick-stock'),
              controller: _stock,
              keyboardType: const TextInputType.numberWithOptions(signed: true),
              decoration: InputDecoration(
                  labelText: 'On hand', helperText: 'Now ${widget.onHand}. A change is saved as a count (manager PIN).'),
            ),
          if (below)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('This price is below cost.', style: TextStyle(color: lossColor)),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('quick-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
