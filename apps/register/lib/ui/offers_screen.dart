import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/offer.dart';
import '../domain/product.dart';
import '../services.dart';
import 'deal_dialog.dart';
import 'problems.dart';
import 'theme.dart';

/// Member offers and daily offers (near-expiry and the like). An offer
/// price below cost is raised to cost, here and at the till.
class OffersScreen extends StatefulWidget {
  const OffersScreen({super.key, required this.services});
  final RegisterServices services;

  @override
  State<OffersScreen> createState() => _OffersScreenState();
}

class _OffersScreenState extends State<OffersScreen> {
  List<(Offer, Product?)> _rows = const [];

  RegisterServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    _load();
    s.offers.changed.addListener(_load);
  }

  @override
  void dispose() {
    s.offers.changed.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final now = s.clock();
    final offers = (await s.offers.all()).where((o) => o.endsAt == null || o.endsAt!.isAfter(now)).toList()
      ..sort((a, b) => (a.endsAt ?? DateTime(9999)).compareTo(b.endsAt ?? DateTime(9999)));
    final rows = [for (final o in offers) (o, await s.products.byId(o.productId))];
    if (mounted) setState(() => _rows = rows);
  }

  Future<void> _edit([Offer? existing, Product? product]) async {
    final o = await showDialog<Offer>(
        context: context, builder: (_) => OfferDialog(services: s, existing: existing, product: product));
    if (o != null && await _saveOffer(o)) await _load();
  }

  Future<void> _editDeal([Offer? existing]) async {
    final offers = await showDialog<List<Offer>>(
        context: context, builder: (_) => DealDialog(services: s, existing: existing));
    if (offers == null) return;
    for (final o in offers) {
      if (!await _saveOffer(o)) break;
    }
    await _load();
  }

  /// Saves [o]; says so on screen if this till could not.
  Future<bool> _saveOffer(Offer o) async {
    try {
      await s.offers.save(o);
    } catch (e) {
      if (mounted) tellCashier('The offer was not saved ($e). Try again.', context: context);
      return false;
    }
    s.sync?.nudge();
    return true;
  }

  Future<void> _end(Offer o) async {
    final ok = await _saveOffer(Offer(
        id: o.id,
        productId: o.productId,
        priceCents: o.priceCents,
        label: o.label,
        membersOnly: o.membersOnly,
        startsAt: o.startsAt,
        endsAt: o.endsAt,
        active: false,
        buyQuantity: o.buyQuantity,
        productIds: o.productIds,
        showOnReceipt: o.showOnReceipt));
    if (ok) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final now = s.clock();
    return Scaffold(
      appBar: AppBar(title: const Text('Offers')),
      floatingActionButton: Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.end, children: [
        FloatingActionButton.extended(
          heroTag: 'deal-add',
          key: const Key('deal-add'),
          onPressed: _editDeal,
          icon: const Icon(Icons.layers_outlined),
          label: const Text('Buy N for \$X'),
        ),
        FloatingActionButton.extended(
          heroTag: 'offer-add',
          key: const Key('offer-add'),
          onPressed: _edit,
          icon: const Icon(Icons.add),
          label: const Text('New offer'),
        ),
      ]),
      body: _rows.isEmpty
          ? const Center(
              child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('No offers running. Add a member offer, a daily offer for stock near its use-by date, '
                  'or a multi-buy like 2 for \$30 or any 4 Haldiram 200g for \$9.',
                  textAlign: TextAlign.center),
            ))
          : ListView.separated(
              padding: const EdgeInsets.only(bottom: 96),
              itemCount: _rows.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final (o, p) = _rows[i];
                final live = o.liveAt(now);
                return ListTile(
                  key: Key('offer-${o.id}'),
                  leading: Icon(o.membersOnly ? Icons.card_membership : Icons.local_offer_outlined),
                  title: Text(o.isMultiBuy
                      ? o.dealProducts.length == 1
                          ? 'Buy ${o.buyQuantity} ${p?.name ?? ''}'
                          : 'Any ${o.buyQuantity} of ${o.dealProducts.length} products'
                      : p?.name ?? 'Product no longer sold'),
                  subtitle: Text([
                    o.displayLabel,
                    if (o.showOnReceipt) 'On receipt',
                    if (o.membersOnly) 'Members only',
                    live ? 'On now' : 'Starts ${_when(o.startsAt!)}',
                    o.endsAt == null ? 'No end date' : 'Ends ${_when(o.endsAt!)}',
                  ].join(' · ')),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Text('${o.isMultiBuy ? '${o.buyQuantity} for ' : ''}${formatCents(o.priceCents)}',
                          style: Theme.of(context).textTheme.titleMedium),
                      if (p != null && !o.isMultiBuy)
                        Text('was ${formatCents(p.priceCents)}', style: Theme.of(context).textTheme.bodySmall),
                    ]),
                    IconButton(
                        key: Key('offer-end-${o.id}'),
                        tooltip: 'End offer',
                        onPressed: () => _end(o),
                        icon: const Icon(Icons.stop_circle_outlined)),
                  ]),
                  onTap: o.isMultiBuy ? () => _editDeal(o) : () => _edit(o, p),
                );
              },
            ),
    );
  }
}

String _when(DateTime t) {
  final l = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.day}/${l.month} ${two(l.hour)}:${two(l.minute)}';
}

enum OfferLength {
  today('Until close today'),
  days3('3 days'),
  week('7 days'),
  open('No end date'),
  custom('Pick dates');

  const OfferLength(this.label);
  final String label;

  DateTime? endFrom(DateTime now) {
    final midnight = DateTime(now.year, now.month, now.day + 1);
    return switch (this) {
      today => midnight,
      days3 => midnight.add(const Duration(days: 2)),
      week => midnight.add(const Duration(days: 6)),
      open || custom => null,
    };
  }
}

/// Make or change one offer: product, price, who gets it and how long.
class OfferDialog extends StatefulWidget {
  const OfferDialog({super.key, required this.services, this.existing, this.product});
  final RegisterServices services;
  final Offer? existing;
  final Product? product;

  @override
  State<OfferDialog> createState() => _OfferDialogState();
}

class _OfferDialogState extends State<OfferDialog> {
  late Product? _product = widget.product;
  late final _price = TextEditingController(
      text: widget.existing == null ? '' : (widget.existing!.priceCents / 100).toStringAsFixed(2));
  late final _label = TextEditingController(text: widget.existing?.label ?? '');
  late bool _membersOnly = widget.existing?.membersOnly ?? false;
  late bool _onReceipt = widget.existing?.showOnReceipt ?? false;
  OfferLength _length = OfferLength.today;
  DateTimeRange? _range;

  String _day(DateTime d) => '${d.day}/${d.month}/${d.year}';

  Future<void> _pickDates() async {
    final now = widget.services.clock();
    final today = DateTime(now.year, now.month, now.day);
    final r = await showDateRangePicker(
      context: context,
      firstDate: today,
      lastDate: today.add(const Duration(days: 366)),
      initialDateRange: _range ?? DateTimeRange(start: today, end: today.add(const Duration(days: 6))),
      helpText: 'Offer runs from and to (both days included)',
    );
    if (r != null && mounted) {
      setState(() {
        _range = r;
        _length = OfferLength.custom;
      });
    }
  }
  final _search = TextEditingController();
  List<Product> _results = const [];
  List<Offer> _running = const [];

  @override
  void initState() {
    super.initState();
    final now = widget.services.clock();
    widget.services.offers.all().then((all) {
      if (mounted) setState(() => _running = all.where((o) => o.id != widget.existing?.id && (o.endsAt == null || o.endsAt!.isAfter(now))).toList());
    });
  }

  @override
  void dispose() {
    _price.dispose();
    _label.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _find(String q) async {
    final svc = widget.services;
    final byCode = await svc.products.findByBarcode(q);
    final r = byCode != null ? [byCode] : await svc.products.search(q, limit: 8);
    if (mounted) setState(() => _results = r);
  }

  @override
  Widget build(BuildContext context) {
    final p = _product;
    final price = parseDollars(_price.text);
    final floor = p == null ? null : costFloorCents(p.costCents, gstFree: p.gstFree);
    final raised = price != null && floor != null && price < floor;
    final notCheaper = price != null && p != null && price >= p.priceCents;
    final canSave = p != null && price != null && !notCheaper && (_length != OfferLength.custom || _range != null);
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: Text(widget.existing == null ? 'New offer' : 'Change offer'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (p == null) ...[
              TextField(
                key: const Key('offer-product-search'),
                controller: _search,
                autofocus: true,
                decoration: const InputDecoration(prefixIcon: Icon(Icons.qr_code_scanner), hintText: 'Scan or search product'),
                onChanged: _find,
                onSubmitted: _find,
              ),
              for (final r in _results)
                ListTile(
                  key: Key('offer-pick-${r.id}'),
                  title: Text(r.name),
                  trailing: Text(formatCents(r.priceCents)),
                  onTap: () => setState(() => _product = r),
                ),
            ] else ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(p.name, style: t.titleMedium),
                subtitle: Text('Shelf ${formatCents(p.priceCents)} · cost ${formatCents(p.costCents)} ex GST'
                    '${p.memberPriceCents != null ? ' · member ${formatCents(p.memberPriceCents!)}' : ''}'),
                trailing: widget.existing == null
                    ? TextButton(onPressed: () => setState(() => _product = null), child: const Text('Change'))
                    : null,
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('offer-price'),
                controller: _price,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Offer price (incl. GST)', prefixText: r'$'),
                onChanged: (_) => setState(() {}),
              ),
              if (raised)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Below cost: it will sell at ${formatCents(floor)}, the lowest price that covers cost.',
                      key: const Key('offer-floor'), style: t.bodySmall?.copyWith(color: lossColor)),
                ),
              for (final o in _running.where((o) => o.dealProducts.contains(p.id)))
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                      '${o.isMultiBuy ? 'A multi-buy' : 'Another offer'} on this product is already set '
                      '(${o.isMultiBuy ? '${o.buyQuantity} for ' : ''}${formatCents(o.priceCents)}${o.membersOnly ? ', members' : ''}). '
                      'The customer gets the lowest price, not both.',
                      key: Key('offer-clash-${o.id}'),
                      style: t.bodySmall?.copyWith(color: lowStockColor)),
                ),
              if (notCheaper)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('An offer must be cheaper than the shelf price.', style: t.bodySmall?.copyWith(color: lossColor)),
                ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('offer-label'),
                controller: _label,
                decoration: const InputDecoration(
                    labelText: 'Offer name for staff (optional)', hintText: 'Near expiry, Member special'),
                onChanged: (_) => setState(() {}),
              ),
              SwitchListTile(
                key: const Key('offer-on-receipt'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Print the offer name on the receipt'),
                subtitle: const Text('Off: customers only see the lower price.'),
                value: _onReceipt,
                onChanged: (v) => setState(() => _onReceipt = v),
              ),
              SwitchListTile(
                key: const Key('offer-members'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Members only'),
                value: _membersOnly,
                onChanged: (v) => setState(() => _membersOnly = v),
              ),
              const SizedBox(height: 4),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final l in OfferLength.values)
                  ChoiceChip(
                    key: Key('offer-length-${l.name}'),
                    label: Text(l.label),
                    selected: _length == l,
                    onSelected: (_) => l == OfferLength.custom ? _pickDates() : setState(() => _length = l),
                  ),
              ]),
              if (_length == OfferLength.custom && _range != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('Runs ${_day(_range!.start)} to ${_day(_range!.end)}, all day.',
                      key: const Key('offer-range'), style: t.bodyMedium),
                ),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('offer-save'),
          onPressed: !canSave
              ? null
              : () {
                  final now = widget.services.clock();
                  Navigator.pop(
                      context,
                      Offer(
                        id: widget.existing?.id ?? widget.services.newId(),
                        productId: p.id,
                        priceCents: raised ? floor : price,
                        label: _label.text.trim(),
                        membersOnly: _membersOnly,
                        showOnReceipt: _onReceipt,
                        startsAt: _length == OfferLength.custom ? _range!.start : widget.existing?.startsAt ?? now,
                        endsAt: _length == OfferLength.custom
                            ? DateTime(_range!.end.year, _range!.end.month, _range!.end.day + 1)
                            : _length.endFrom(now),
                      ));
                },
          child: const Text('Save offer'),
        ),
      ],
    );
  }
}
