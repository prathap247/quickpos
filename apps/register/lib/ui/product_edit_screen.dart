import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../data/product_repository.dart';
import '../domain/product.dart';
import 'problems.dart';
import 'theme.dart';

/// Add or change one product. Used at the front desk when a delivery brings
/// a new item: scan the barcode into the first field, type cost and price.
class ProductEditScreen extends StatefulWidget {
  const ProductEditScreen({super.key, required this.repo, required this.newId, this.product, this.barcode});
  final ProductRepository repo;
  final String Function() newId;
  final Product? product;

  /// Pre-filled barcode, e.g. an unknown code just scanned at the register.
  final String? barcode;

  @override
  State<ProductEditScreen> createState() => _ProductEditScreenState();
}

class _ProductEditScreenState extends State<ProductEditScreen> {
  final _form = GlobalKey<FormState>();
  late final Product? p = widget.product;
  late final _barcode = TextEditingController(text: p?.barcodes.join(', ') ?? widget.barcode ?? '');
  late final _name = TextEditingController(text: p?.name ?? '');
  late final _category = TextEditingController(text: p?.category ?? '');
  late final _cost = TextEditingController(text: p == null ? '' : _plain(p!.costCents));
  late final _price = TextEditingController(text: p == null ? '' : _plain(p!.priceCents));
  late final _member = TextEditingController(
      text: p?.memberPriceCents == null ? '' : _plain(p!.memberPriceCents!));
  late final _reorder = TextEditingController(text: p?.reorderAt?.toString() ?? '');
  late bool _gstFree = p?.gstFree ?? false;
  late bool _ageRestricted = p?.ageRestricted ?? false;
  late bool _openPrice = p?.openPrice ?? false;
  late bool _byWeight = p?.soldByWeight ?? false;
  late final _packOf = TextEditingController();
  late final _packUnits = TextEditingController(text: p?.packUnits?.toString() ?? '');
  bool _saving = false;
  String? _barcodeError;
  String? _packError;

  @override
  void initState() {
    super.initState();
    // Show the single's first barcode, or its name.
    final single = p?.isPack == true ? p!.packOfId : null;
    if (single != null) {
      widget.repo.byId(single).then((s) {
        if (s != null && mounted) setState(() => _packOf.text = s.barcodes.isNotEmpty ? s.barcodes.first : s.name);
      });
    }
  }

  static String _plain(int c) => '${c ~/ 100}.${(c % 100).toString().padLeft(2, '0')}';

  @override
  void dispose() {
    for (final c in [_barcode, _name, _category, _cost, _price, _member, _reorder, _packOf, _packUnits]) {
      c.dispose();
    }
    super.dispose();
  }

  List<String> get _codes => _barcode.text
      .split(RegExp(r'[,\s]+'))
      .where((c) => c.isNotEmpty)
      .toSet()
      .toList();

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _barcodeError = null;
      _packError = null;
    });
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      await _checkAndSave();
    } catch (e) {
      if (mounted) tellCashier('The product was not saved ($e). Try again.', context: context);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _checkAndSave() async {
    final id = p?.id ?? widget.newId();
    // A pack: find its single by barcode, or by an exact name.
    String? packOf;
    final packText = _packOf.text.trim();
    if (packText.isNotEmpty) {
      var single = await widget.repo.findByBarcode(packText);
      if (single == null) {
        final named = (await widget.repo.search(packText, limit: 5))
            .where((x) => x.name.toLowerCase() == packText.toLowerCase())
            .toList();
        if (named.length == 1) single = named.first;
      }
      final problem = single == null
          ? 'No product with that barcode or name'
          : single.id == id
              ? 'A pack cannot be a pack of itself'
              : single.isPack
                  ? '"${single.name}" is itself a pack'
                  : null;
      if (problem != null) {
        setState(() {
          _saving = false;
          _packError = problem;
        });
        return;
      }
      packOf = single!.id;
    }
    for (final code in _codes) {
      final other = await widget.repo.findByBarcode(code);
      if (other != null && other.id != id) {
        setState(() {
          _saving = false;
          _barcodeError = 'Barcode $code already belongs to "${other.name}"';
        });
        return;
      }
    }
    final product = Product(
      id: id,
      name: _name.text.trim(),
      barcodes: _codes,
      priceCents: parseDollars(_price.text) ?? 0,
      costCents: parseDollars(_cost.text) ?? 0,
      memberPriceCents: _member.text.trim().isEmpty ? null : parseDollars(_member.text),
      gstFree: _gstFree,
      category: _category.text.trim().isEmpty ? null : _category.text.trim(),
      reorderAt: int.tryParse(_reorder.text.trim()),
      ageRestricted: _ageRestricted,
      soldByWeight: packOf == null && _byWeight,
      packOfId: packOf,
      packUnits: packOf == null ? null : int.tryParse(_packUnits.text.trim()),
      openPrice: _openPrice && packOf == null && !_byWeight,
    );
    await widget.repo.upsertAll([product]);
    if (mounted) Navigator.of(context).pop(product);
  }

  String? _money(String? v, {bool required = false}) {
    if (v == null || v.trim().isEmpty) return required ? 'Required' : null;
    return parseDollars(v) == null ? 'Enter an amount like 4.50' : null;
  }

  @override
  Widget build(BuildContext context) {
    final price = parseDollars(_price.text);
    final cost = parseDollars(_cost.text);
    final margin = price == null || cost == null
        ? null
        : marginBasisPoints(priceCents: price, costCents: cost, gstFree: _gstFree);
    final below = price != null && cost != null &&
        isBelowCost(priceCents: price, costCents: cost, gstFree: _gstFree);

    return Scaffold(
      appBar: AppBar(title: Text(p == null ? 'New product' : 'Edit product')),
      body: Form(
        key: _form,
        onChanged: () => setState(() {}),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  TextFormField(
                    key: const Key('edit-barcode'),
                    controller: _barcode,
                    autofocus: p == null && widget.barcode == null,
                    decoration: InputDecoration(
                      labelText: 'Barcode',
                      helperText: 'Scan or type. Separate several with commas.',
                      prefixIcon: const Icon(Icons.qr_code_scanner),
                      errorText: _barcodeError,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    key: const Key('edit-name'),
                    controller: _name,
                    autofocus: widget.barcode != null,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(labelText: 'Product name'),
                    validator: (v) => (v ?? '').trim().isEmpty ? 'Required' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _category,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(labelText: 'Category (optional)'),
                  ),
                  const SizedBox(height: 16),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: TextFormField(
                        key: const Key('edit-cost'),
                        controller: _cost,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                            labelText: _byWeight ? 'Cost per kg (ex GST)' : 'Cost (ex GST)', prefixText: '\$'),
                        validator: _money,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        key: const Key('edit-price'),
                        controller: _price,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                            labelText: _byWeight ? 'Price per kg (inc GST)' : 'Sell price (inc GST)', prefixText: '\$'),
                        validator: (v) => _money(v, required: !_openPrice),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _member,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Member price (optional)', prefixText: '\$'),
                    validator: _money,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    key: const Key('edit-reorder'),
                    controller: _reorder,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Low stock alert at (optional)',
                      helperText: 'Shows as running low at this many or fewer. Empty uses the store setting.',
                    ),
                    validator: (v) {
                      final t = (v ?? '').trim();
                      if (t.isEmpty) return null;
                      final n = int.tryParse(t);
                      return n == null || n < 0 || n > 1000000 ? 'Enter a whole number, 0 or more' : null;
                    },
                  ),
                  SwitchListTile(
                    key: const Key('edit-gst-free'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('GST-free'),
                    subtitle: const Text('Basic food such as fresh fruit, bread and milk'),
                    value: _gstFree,
                    onChanged: (v) => setState(() => _gstFree = v),
                  ),
                  SwitchListTile(
                    key: const Key('edit-by-weight'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Sold by weight'),
                    subtitle: const Text('Prices and cost per kg; stock in kg. Add the scale\'s item code (PLU) as a barcode.'),
                    value: _byWeight,
                    onChanged: _packOf.text.trim().isNotEmpty ? null : (v) => setState(() => _byWeight = v),
                  ),
                  if (!_byWeight) ...[
                    const SizedBox(height: 8),
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        flex: 2,
                        child: TextFormField(
                          key: const Key('edit-pack-of'),
                          controller: _packOf,
                          decoration: InputDecoration(
                            labelText: 'Pack of (optional)',
                            helperText: 'Barcode or name of the single, for a carton or six-pack',
                            errorText: _packError,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          key: const Key('edit-pack-units'),
                          controller: _packUnits,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Singles in pack'),
                          validator: (v) {
                            if (_packOf.text.trim().isEmpty) return null;
                            final n = int.tryParse((v ?? '').trim());
                            return n == null || n < 2 || n > 1000 ? '2 or more' : null;
                          },
                        ),
                      ),
                    ]),
                  ],
                  SwitchListTile(
                    key: const Key('edit-open-price'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Department key: price typed at the till'),
                    subtitle: const Text('For items with no barcode, like "Fruit & veg", "Deli" or "Bag". '
                        'Shows as a button on the sale screen; no stock is kept.'),
                    value: _openPrice,
                    onChanged: (v) => setState(() => _openPrice = v),
                  ),
                  SwitchListTile(
                    key: const Key('edit-age-restricted'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('18+ only'),
                    subtitle: const Text('Alcohol and tobacco: the till asks the cashier to check age'),
                    value: _ageRestricted,
                    onChanged: (v) => setState(() => _ageRestricted = v),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    margin == null
                        ? 'Enter cost and sell price to see profit'
                        : 'Profit ${formatBasisPoints(margin)}${below ? ' · sells below cost' : ''}',
                    key: const Key('edit-margin'),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: margin == null ? null : (below ? lossColor : profitColor)),
                  ),
                  const SizedBox(height: 24),
                  FilledButton(
                    key: const Key('edit-save'),
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? 'Saving…' : 'Save product'),
                  ),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
