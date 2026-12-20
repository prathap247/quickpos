import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/offer.dart';
import '../domain/product.dart';
import '../services.dart';
import 'offers_screen.dart' show OfferLength;
import 'theme.dart';

/// One step of a multi-buy: buy [quantity] for [priceCents].
class _Tier {
  _Tier({String quantity = '', String price = ''})
      : quantity = TextEditingController(text: quantity),
        price = TextEditingController(text: price);
  final TextEditingController quantity;
  final TextEditingController price;

  int? get n {
    final v = int.tryParse(quantity.text.trim());
    return v == null || v < 2 || v > 99 ? null : v;
  }

  int? get cents {
    final v = parseDollars(price.text.trim());
    return v == null || v <= 0 ? null : v;
  }

  void dispose() {
    quantity.dispose();
    price.dispose();
  }
}

/// Make or change a multi-buy: "2 for $30", and mix and match across
/// products, e.g. any 4 Haldiram 200g packets for $9. A new deal can have
/// more steps ("2 for $5", "4 for $9"); each is saved as its own offer.
/// Returns the offers to save, or null when cancelled.
class DealDialog extends StatefulWidget {
  const DealDialog({super.key, required this.services, this.existing});
  final RegisterServices services;
  final Offer? existing;

  @override
  State<DealDialog> createState() => _DealDialogState();
}

class _DealDialogState extends State<DealDialog> {
  final _search = TextEditingController();
  late final _label = TextEditingController(text: widget.existing?.label ?? '');
  late final List<_Tier> _tiers = [
    widget.existing == null
        ? _Tier()
        : _Tier(
            quantity: '${widget.existing!.buyQuantity}',
            price: (widget.existing!.priceCents / 100).toStringAsFixed(2)),
  ];
  final List<Product> _chosen = [];
  List<Product> _results = const [];
  late bool _membersOnly = widget.existing?.membersOnly ?? false;
  late bool _onReceipt = widget.existing?.showOnReceipt ?? false;
  OfferLength _length = OfferLength.week;
  DateTimeRange? _range;

  RegisterServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      _length = e.endsAt == null ? OfferLength.open : OfferLength.custom;
      if (e.endsAt != null) {
        final start = e.startsAt ?? s.clock();
        final end = e.endsAt!.subtract(const Duration(days: 1));
        _range = DateTimeRange(start: DateTime(start.year, start.month, start.day), end: end.isBefore(start) ? start : end);
      }
      _loadChosen(e.dealProducts);
    }
  }

  Future<void> _loadChosen(Iterable<String> ids) async {
    final found = <Product>[];
    for (final id in ids) {
      final p = await s.products.byId(id);
      if (p != null) found.add(p);
    }
    if (mounted) setState(() => _chosen.addAll(found));
  }

  @override
  void dispose() {
    _search.dispose();
    _label.dispose();
    for (final t in _tiers) {
      t.dispose();
    }
    super.dispose();
  }

  Future<void> _find(String q) async {
    if (q.trim().isEmpty) {
      setState(() => _results = const []);
      return;
    }
    final byCode = await s.products.findByBarcode(q.trim());
    final r = byCode != null ? [byCode] : await s.products.search(q, limit: 100);
    if (mounted) setState(() => _results = [for (final p in r) if (!p.soldByWeight) p]);
  }

  void _add(Product p) {
    if (_chosen.any((c) => c.id == p.id)) return;
    setState(() => _chosen.add(p));
  }

  Future<void> _pickDates() async {
    final now = s.clock();
    final today = DateTime(now.year, now.month, now.day);
    final r = await showDateRangePicker(
      context: context,
      firstDate: today,
      lastDate: today.add(const Duration(days: 366)),
      initialDateRange: _range ?? DateTimeRange(start: today, end: today.add(const Duration(days: 6))),
      helpText: 'Deal runs from and to (both days included)',
    );
    if (r != null && mounted) {
      setState(() {
        _range = r;
        _length = OfferLength.custom;
      });
    }
  }

  /// The lowest price a set of [n] can sell for: the cheapest products' cost.
  int _floor(int n) {
    if (_chosen.isEmpty) return 0;
    final f = _chosen.map((p) => costFloorCents(p.costCents, gstFree: p.gstFree)).reduce((a, b) => a < b ? a : b);
    return f * n;
  }

  String _tierLabel(int n, int cents) => '$n for ${formatCents(cents)}';

  bool get _canSave =>
      _chosen.isNotEmpty &&
      _tiers.every((t) => t.n != null && t.cents != null) &&
      _tiers.map((t) => t.n).toSet().length == _tiers.length &&
      (_length != OfferLength.custom || _range != null);

  void _save() {
    final now = s.clock();
    final ids = [for (final p in _chosen) p.id];
    final label = _label.text.trim();
    final startsAt = _length == OfferLength.custom ? _range!.start : widget.existing?.startsAt ?? now;
    final endsAt = _length == OfferLength.custom
        ? DateTime(_range!.end.year, _range!.end.month, _range!.end.day + 1)
        : _length.endFrom(now);
    Navigator.pop(context, [
      for (final (i, t) in _tiers.indexed)
        Offer(
          id: i == 0 ? widget.existing?.id ?? s.newId() : s.newId(),
          productId: ids.first,
          productIds: ids,
          buyQuantity: t.n!,
          priceCents: t.cents! < _floor(t.n!) ? _floor(t.n!) : t.cents!,
          label: label.isEmpty || _tiers.length > 1 ? (label.isEmpty ? _tierLabel(t.n!, t.cents!) : '$label ${_tierLabel(t.n!, t.cents!)}') : label,
          membersOnly: _membersOnly,
          showOnReceipt: _onReceipt,
          startsAt: startsAt,
          endsAt: endsAt,
        ),
    ]);
  }

  String _day(DateTime d) => '${d.day}/${d.month}/${d.year}';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final notChosen = [for (final r in _results) if (!_chosen.any((c) => c.id == r.id)) r];
    return AlertDialog(
      title: Text(widget.existing == null ? 'New multi-buy' : 'Change multi-buy'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Buy any mix of these products', style: t.titleSmall),
            const SizedBox(height: 4),
            if (_chosen.isEmpty)
              Text('Search, then tap products to add them. "Add all" adds every match, e.g. all Haldiram 200g flavours.',
                  style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant))
            else
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final p in _chosen)
                  InputChip(
                    key: Key('deal-chosen-${p.id}'),
                    label: Text('${p.name} ${formatCents(p.priceCents)}'),
                    onDeleted: () => setState(() => _chosen.removeWhere((c) => c.id == p.id)),
                  ),
              ]),
            const SizedBox(height: 8),
            TextField(
              key: const Key('deal-search'),
              controller: _search,
              autofocus: widget.existing == null,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.qr_code_scanner), hintText: 'Scan or search, e.g. haldiram 200g'),
              onChanged: _find,
              onSubmitted: _find,
            ),
            if (notChosen.isNotEmpty) ...[
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const Key('deal-add-all'),
                  onPressed: () => setState(() => _chosen.addAll(notChosen)),
                  icon: const Icon(Icons.playlist_add),
                  label: Text('Add all ${notChosen.length}'),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: ListView(shrinkWrap: true, children: [
                  for (final r in notChosen)
                    ListTile(
                      key: Key('deal-pick-${r.id}'),
                      dense: true,
                      leading: const Icon(Icons.add_circle_outline),
                      title: Text(r.name),
                      trailing: Text(formatCents(r.priceCents)),
                      onTap: () => _add(r),
                    ),
                ]),
              ),
            ],
            const SizedBox(height: 12),
            Text('Deal', style: t.titleSmall),
            for (final (i, tier) in _tiers.indexed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  const Text('Buy '),
                  SizedBox(
                    width: 64,
                    child: TextField(
                      key: Key('deal-qty-$i'),
                      controller: tier.quantity,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      decoration: const InputDecoration(hintText: '2', isDense: true),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const Text('  for  '),
                  Expanded(
                    child: TextField(
                      key: Key('deal-price-$i'),
                      controller: tier.price,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(prefixText: r'$', hintText: '30.00', isDense: true),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  if (_tiers.length > 1)
                    IconButton(
                      key: Key('deal-tier-remove-$i'),
                      tooltip: 'Remove',
                      onPressed: () => setState(() => _tiers.removeAt(i).dispose()),
                      icon: const Icon(Icons.close),
                    ),
                ]),
              ),
            for (final tier in _tiers)
              if (tier.n != null && tier.cents != null && tier.cents! < _floor(tier.n!))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                      '${tier.n} for ${formatCents(tier.cents!)} is below cost: it will sell at ${formatCents(_floor(tier.n!))}.',
                      key: const Key('deal-floor'),
                      style: t.bodySmall?.copyWith(color: lossColor)),
                ),
            if (widget.existing == null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('deal-add-tier'),
                  onPressed: () => setState(() => _tiers.add(_Tier())),
                  icon: const Icon(Icons.add),
                  label: const Text('Add another step, e.g. 4 for \$9'),
                ),
              ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('deal-label'),
              controller: _label,
              decoration: const InputDecoration(labelText: 'Deal name (optional)', hintText: 'Haldiram 200g'),
            ),
            SwitchListTile(
              key: const Key('deal-on-receipt'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Print the deal name on the receipt'),
              value: _onReceipt,
              onChanged: (v) => setState(() => _onReceipt = v),
            ),
            SwitchListTile(
              key: const Key('deal-members'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Members only'),
              value: _membersOnly,
              onChanged: (v) => setState(() => _membersOnly = v),
            ),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final l in OfferLength.values)
                ChoiceChip(
                  key: Key('deal-length-${l.name}'),
                  label: Text(l.label),
                  selected: _length == l,
                  onSelected: (_) => l == OfferLength.custom ? _pickDates() : setState(() => _length = l),
                ),
            ]),
            if (_length == OfferLength.custom && _range != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Runs ${_day(_range!.start)} to ${_day(_range!.end)}, all day.', style: t.bodyMedium),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('deal-save'), onPressed: _canSave ? _save : null, child: const Text('Save deal')),
      ],
    );
  }
}
