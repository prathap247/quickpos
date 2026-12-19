import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../core/money.dart';
import '../domain/product.dart';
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
  }

  @override
  void dispose() {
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
          child: ListView.separated(
            padding: const EdgeInsets.only(bottom: 88),
            itemCount: _items.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final p = _items[i];
              final m = marginBasisPoints(priceCents: p.priceCents, costCents: p.costCents, gstFree: p.gstFree);
              return ListTile(
                key: Key('product-row-${p.id}'),
                onTap: () => _edit(p),
                title: Text(p.name),
                subtitle: Text([
                  if (p.barcodes.isNotEmpty) p.barcodes.first else 'No barcode',
                  if (p.category != null) p.category!,
                  'Cost ${formatCents(p.costCents)}',
                  if (widget.services.stock != null) '${_onHand[p.id] ?? 0} on hand',
                  if (p.gstFree) 'GST-free',
                ].join(' · ')),
                trailing: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(formatCents(p.priceCents), style: Theme.of(context).textTheme.titleMedium),
                    Text(formatBasisPoints(m),
                        style: TextStyle(color: (m ?? 0) < 0 ? lossColor : profitColor)),
                  ],
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}
