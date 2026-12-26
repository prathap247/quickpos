import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/best_before.dart';
import '../domain/product.dart';
import '../domain/scale_barcode.dart';
import '../domain/stock.dart';
import '../data/stock_repository.dart';
import '../services.dart';
import 'manager_approval.dart';
import 'camera_scan.dart';
import 'problems.dart';
import 'receive_order_screen.dart';
import 'shift_gate.dart';
import 'theme.dart';

enum StockMode {
  receive('Receive delivery', Icons.local_shipping_outlined),
  adjust('Adjust', Icons.tune),
  count('Count', Icons.fact_check_outlined);

  const StockMode(this.label, this.icon);
  final String label;
  final IconData icon;
}

/// Stock on hand, deliveries, adjustments and stocktake counts.
/// Anyone can receive a delivery; adjusting and counting need a manager.
class StockScreen extends StatefulWidget {
  const StockScreen({super.key, required this.services, this.session});
  final RegisterServices services;
  final RegisterSession? session;

  @override
  State<StockScreen> createState() => _StockScreenState();
}

class _StockScreenState extends State<StockScreen> {
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  StockMode _mode = StockMode.receive;
  String? _approvedBy;
  List<Product> _items = const [];
  Map<String, int> _onHand = const {};
  int _lowDefault = defaultLowStock;
  List<StockMoveView> _recent = const [];

  RegisterServices get s => widget.services;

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
    _queryFocus.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final items = await s.products.search(_query.text, limit: 200);
    // A pack shows how many whole packs its single's stock makes.
    final onHand = await s.stock!.onHand({for (final p in items) p.stockProductId});
    for (final p in items.where((p) => p.isPack)) {
      onHand[p.id] = (onHand[p.packOfId!] ?? 0) ~/ p.packUnits!;
    }
    final recent = await s.stock!.recent(limit: 30);
    final low = await s.stock!.lowStockDefault();
    if (!mounted) return;
    setState(() {
      _lowDefault = low;
      _items = items;
      _onHand = onHand;
      _recent = recent;
    });
  }

  Future<void> _setMode(StockMode m) async {
    if (m != StockMode.receive && _approvedBy == null) {
      final staffRepo = s.staff;
      if (staffRepo != null) {
        final ok = await approveByManager(context,
            repo: staffRepo, current: widget.session?.staff, action: '${m.label} stock needs a manager.');
        if (ok == null) return;
        _approvedBy = ok.name;
      } else {
        _approvedBy = widget.session?.staff.name ?? '';
      }
    }
    setState(() => _mode = m);
  }

  /// A scanned barcode opens that product straight away.
  Future<void> _submit(String text) async {
    final p = await s.products.findByBarcode(text.trim());
    if (p != null) {
      _query.clear();
      await _open(p);
    } else {
      await _refresh();
      if (_items.length == 1) await _open(_items.first);
    }
  }

  Future<void> _open(Product scanned) async {
    // A pack's stock is its single's. Deliveries can be entered in packs;
    // adjustments and counts are in singles.
    var p = scanned;
    Product? pack;
    if (scanned.isPack) {
      final single = await s.products.byId(scanned.packOfId!);
      if (single == null) return;
      p = single;
      if (_mode == StockMode.receive) pack = scanned;
    }
    final now = (await s.stock!.onHand([p.id]))[p.id] ?? 0;
    if (!mounted) return;
    final entry = await showDialog<_Entry>(
      context: context,
      builder: (_) => _EntryDialog(product: p, onHand: now, mode: _mode, pack: pack),
    );
    if (entry == null) return;
    final who = _mode == StockMode.receive ? widget.session?.staff.name : (_approvedBy ?? widget.session?.staff.name);
    final reason = switch (_mode) {
      StockMode.receive => StockReason.receive,
      StockMode.adjust => StockReason.adjust,
      StockMode.count => StockReason.stocktake,
    };
    final each = pack?.packUnits ?? 1;
    final qty = _mode == StockMode.count ? entry.quantity - now : entry.quantity * each;
    final unitCost = entry.unitCostCents == null ? null : (entry.unitCostCents! + each ~/ 2) ~/ each;
    // The server takes one move of up to 10 million (units, or grams = 10 tonnes).
    if (qty.abs() > maxStockMove) {
      if (mounted) tellCashier('That is too much for one entry. Enter it in smaller parts.', context: context);
      return;
    }
    if (qty != 0) {
      try {
        await s.stock!.record(StockMove(
          id: s.newId(),
          productId: p.id,
          quantity: qty,
          reason: reason,
          note: entry.note,
          staffName: (who == null || who.isEmpty) ? null : who,
          unitCostCents: unitCost,
          expiresOn: entry.expiresOn,
          createdAt: s.clock(),
        ));
      } catch (e) {
        if (mounted) tellCashier('Stock for ${p.name} was not changed ($e). Try again.', context: context);
        return;
      }
    }
    // A new cost: offer a price that keeps the margin, on what was received.
    final priced = pack ?? p;
    if (entry.unitCostCents != null && entry.unitCostCents != priced.costCents) {
      final newPrice = mounted
          ? await showDialog<int>(
              context: context,
              builder: (_) => CostChangeDialog(product: priced, newCostCents: entry.unitCostCents!),
            )
          : null;
      try {
        await s.products.upsertAll([
          priced.copyWith(costCents: entry.unitCostCents, priceCents: newPrice),
          if (pack != null && unitCost != p.costCents) p.copyWith(costCents: unitCost),
        ]);
      } catch (e) {
        // The stock is in; only the new cost or price is missing.
        if (mounted) tellCashier('Stock was saved, but the new cost was not ($e). Change it on the product.', context: context);
      }
    }
    s.sync?.nudge();
    if (!mounted) return;
    String q(int n) => p.soldByWeight ? formatKg(n) : '$n';
    final msg = qty == 0
        ? '${p.name}: count matches, nothing changed'
        : '${p.name}: ${qty > 0 ? '+' : ''}${q(qty)}, now ${q(now + qty)} on hand';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    await _refresh();
    _queryFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final list = _productList();
    final history = _history();
    return Scaffold(
      appBar: AppBar(title: const Text('Stock'), actions: [
        if (s.sync != null)
          TextButton.icon(
            key: const Key('stock-orders'),
            icon: const Icon(Icons.local_shipping_outlined),
            label: const Text('Supplier orders'),
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => ReceiveOrderScreen(services: s, staffName: widget.session?.staff.name)));
              await _refresh();
            },
          ),
      ]),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: SegmentedButton<StockMode>(
            key: const Key('stock-mode'),
            segments: [
              for (final m in StockMode.values)
                ButtonSegment(value: m, icon: Icon(m.icon), label: Text(
                        m == StockMode.receive && MediaQuery.sizeOf(context).width < 600 ? 'Receive' : m.label,
                        key: Key('stock-mode-${m.name}'))),
            ],
            selected: {_mode},
            onSelectionChanged: (v) => _setMode(v.first),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            key: const Key('stock-search'),
            controller: _query,
            focusNode: _queryFocus,
            autofocus: true,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.qr_code_scanner),
              suffixIcon: cameraScanAvailable
                  ? IconButton(
                      key: const Key('stock-camera'),
                      tooltip: 'Scan with the camera',
                      icon: const Icon(Icons.photo_camera_outlined),
                      onPressed: () async {
                        final code = await scanWithCamera(context);
                        if (code != null && mounted) await _submit(code);
                      },
                    )
                  : null,
              hintText: switch (_mode) {
                StockMode.receive => 'Scan or search the product delivered',
                StockMode.adjust => 'Scan or search the product to adjust',
                StockMode.count => 'Scan or search the product counted',
              },
            ),
            onChanged: (_) => _refresh(),
            onSubmitted: _submit,
          ),
        ),
        Expanded(
          child: wide
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(flex: 3, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(flex: 2, child: history),
                ])
              : _query.text.isEmpty
                  ? ListView(children: [
                      SizedBox(height: 320, child: list),
                      const Divider(height: 1),
                      SizedBox(height: 360, child: history),
                    ])
                  : list,
        ),
      ]),
    );
  }

  Widget _productList() => ListView.separated(
        itemCount: _items.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (_, i) {
          final p = _items[i];
          final n = _onHand[p.id] ?? 0;
          final low = isLow(p.soldByWeight ? (n + 999) ~/ 1000 : n, p.reorderAt, _lowDefault);
          return ListTile(
            key: Key('stock-row-${p.id}'),
            onTap: () => _open(p),
            title: Text(p.name),
            subtitle: Text([
              p.barcodes.isNotEmpty ? p.barcodes.first : 'No barcode',
              if (p.isPack) 'pack of ${p.packUnits}',
            ].join(' · ')),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(p.soldByWeight ? formatKg(n) : '$n', key: Key('on-hand-${p.id}'),
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(color: n <= 0 ? lossColor : (low ? lowStockColor : null))),
                Text(n <= 0 ? 'out of stock' : (low ? 'running low' : (p.isPack ? 'packs' : 'on hand')),
                    key: Key('stock-state-${p.id}'),
                    style: TextStyle(fontSize: 12, color: n <= 0 ? lossColor : (low ? lowStockColor : null))),
              ],
            ),
          );
        },
      );

  Widget _history() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Recent changes', style: Theme.of(context).textTheme.titleSmall),
        ),
        Expanded(
          child: _recent.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Deliveries, adjustments and counts show here.'),
                )
              : ListView.builder(
                  itemCount: _recent.length,
                  itemBuilder: (_, i) {
                    final v = _recent[i];
                    final m = v.move;
                    final t = m.createdAt.toLocal();
                    final when = '${t.day}/${t.month} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
                    return ListTile(
                      dense: true,
                      title: Text(v.productName),
                      subtitle: Text([m.reason.label, if (m.note != null) m.note!, if (m.staffName != null) m.staffName!, when].join(' · ')),
                      trailing: Text('${m.quantity > 0 ? '+' : ''}${m.quantity}',
                          style: TextStyle(fontWeight: FontWeight.w600, color: m.quantity < 0 ? lossColor : profitColor)),
                    );
                  },
                ),
        ),
      ]);
}

class _Entry {
  const _Entry(this.quantity, {this.note, this.unitCostCents, this.expiresOn});

  /// Receive and adjust: the change. Count: the number counted.
  final int quantity;
  final String? note;
  final int? unitCostCents;

  /// Receive: best-before date, YYYY-MM-DD.
  final String? expiresOn;
}

class _EntryDialog extends StatefulWidget {
  const _EntryDialog({required this.product, required this.onHand, required this.mode, this.pack});
  final Product product;
  final int onHand;
  final StockMode mode;

  /// Receiving in packs (cartons) of [product]: quantity and cost are per pack.
  final Product? pack;

  @override
  State<_EntryDialog> createState() => _EntryDialogState();
}

class _EntryDialogState extends State<_EntryDialog> {
  final _qty = TextEditingController();
  final _expires = TextEditingController();
  late final _cost = TextEditingController(text: ((widget.pack ?? widget.product).costCents / 100).toStringAsFixed(2));
  bool get _kg => widget.product.soldByWeight;

  /// Typed quantity: whole units, or grams for a weighed product (typed in kg).
  int? _parse(String text) {
    final t = text.trim();
    if (_kg) return RegExp(r'^0*([.,]0*)?$').hasMatch(t) && t.isNotEmpty ? 0 : parseKg(t);
    return int.tryParse(t);
  }

  String _show(int n) => _kg ? formatKg(n) : '$n';
  String _note = adjustNotes.first;
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _cost.dispose();
    _expires.dispose();
    super.dispose();
  }

  String? _expiresHelp() {
    if (_expires.text.trim().isEmpty) return null;
    final d = parseBestBefore(_expires.text, DateTime.now());
    return d == null ? null : bestBeforeText(d);
  }

  Future<void> _pickExpiry() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: parseBestBefore(_expires.text, now) ?? now.add(const Duration(days: 7)),
      firstDate: now.subtract(const Duration(days: 60)),
      lastDate: DateTime(now.year + 5, now.month, now.day),
    );
    if (picked != null && mounted) {
      setState(() => _expires.text = '${picked.day}/${picked.month}/${picked.year}');
    }
  }

  void _save() {
    final n = _parse(_qty.text);
    final count = widget.mode == StockMode.count;
    if (n == null || n < 0 || (!count && n == 0) || n > (_kg ? 10000000 : 1000000)) {
      setState(() => _error = _kg
          ? (count ? 'Enter the kg on the shelf, like 12.5 (0 or more)' : 'Enter the kg, like 12.5')
          : count
              ? 'Enter how many are on the shelf (0 or more)'
              : 'Enter a quantity above 0');
      return;
    }
    switch (widget.mode) {
      case StockMode.receive:
        final cost = parseDollars(_cost.text);
        if (cost == null) {
          setState(() => _error = 'Enter the cost, like 2.50');
          return;
        }
        DateTime? expires;
        if (_expires.text.trim().isNotEmpty && !_kg) {
          expires = parseBestBefore(_expires.text, DateTime.now());
          if (expires == null) {
            setState(() => _error = 'Enter the best-before date day first, like 12/1 or 12/01/27');
            return;
          }
        }
        Navigator.of(context).pop(_Entry(n, unitCostCents: cost, expiresOn: expires == null ? null : bestBeforeIso(expires)));
      case StockMode.adjust:
        // Found stock is added; everything else is taken away.
        Navigator.of(context).pop(_Entry(_note == 'Found' ? n : -n, note: _note));
      case StockMode.count:
        Navigator.of(context).pop(_Entry(n));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.product;
    final counted = _parse(_qty.text);
    final pack = widget.pack;
    return AlertDialog(
      title: Text(pack?.name ?? p.name),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('On hand now: ${_show(widget.onHand)}${pack != null ? ' singles of ${p.name}' : ''}',
              key: const Key('entry-on-hand')),
          const SizedBox(height: 12),
          if (widget.mode == StockMode.adjust) ...[
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final n in adjustNotes)
                ChoiceChip(
                  key: Key('adjust-$n'),
                  label: Text(n),
                  selected: _note == n,
                  onSelected: (_) => setState(() => _note = n),
                ),
            ]),
            const SizedBox(height: 12),
          ],
          TextField(
            key: const Key('entry-qty'),
            controller: _qty,
            autofocus: true,
            keyboardType: _kg ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.number,
            decoration: InputDecoration(
              suffixText: _kg ? 'kg' : null,
              helperText: pack != null ? 'Each pack adds ${pack.packUnits} singles' : null,
              labelText: switch (widget.mode) {
                StockMode.receive => pack != null ? 'Packs received' : 'Quantity received',
                StockMode.adjust => _note == 'Found' ? 'Quantity found (adds)' : 'Quantity to remove',
                StockMode.count => 'Counted on the shelf',
              },
            ),
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _save(),
          ),
          if (widget.mode == StockMode.receive) ...[
            const SizedBox(height: 12),
            TextField(
              key: const Key('entry-cost'),
              controller: _cost,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                  labelText: pack != null ? 'Cost per pack (ex GST)' : _kg ? 'Cost per kg (ex GST)' : 'Cost per unit (ex GST)',
                  prefixText: '\$'),
              onSubmitted: (_) => _save(),
            ),
            if (!_kg) ...[
              const SizedBox(height: 12),
              TextField(
                key: const Key('entry-expires'),
                controller: _expires,
                keyboardType: TextInputType.datetime,
                decoration: InputDecoration(
                  labelText: 'Best before (optional)',
                  hintText: 'Day first, like 12/1',
                  helperText: _expiresHelp(),
                  suffixIcon: IconButton(
                    key: const Key('entry-expires-pick'),
                    tooltip: 'Pick a date',
                    icon: const Icon(Icons.calendar_month_outlined),
                    onPressed: _pickExpiry,
                  ),
                ),
                onChanged: (_) => setState(() => _error = null),
                onSubmitted: (_) => _save(),
              ),
            ],
          ],
          if (widget.mode == StockMode.count && counted != null) ...[
            const SizedBox(height: 8),
            Text(
              counted == widget.onHand
                  ? 'Matches the system'
                  : 'Difference ${counted - widget.onHand > 0 ? '+' : ''}${_show(counted - widget.onHand)}',
              key: const Key('entry-diff'),
              style: TextStyle(color: counted < widget.onHand ? lossColor : null),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: lossColor)),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('entry-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}

/// A delivery came in at a new cost. Shows the margin before and after and
/// offers a price that keeps the old margin. Returns the new price, or null
/// to keep the price.
class CostChangeDialog extends StatelessWidget {
  const CostChangeDialog({super.key, required this.product, required this.newCostCents});
  final Product product;
  final int newCostCents;

  @override
  Widget build(BuildContext context) {
    final p = product;
    final was = marginBasisPoints(priceCents: p.priceCents, costCents: p.costCents, gstFree: p.gstFree);
    final now = marginBasisPoints(priceCents: p.priceCents, costCents: newCostCents, gstFree: p.gstFree);
    final up = newCostCents > p.costCents;
    final suggest = up && was != null && was > 0
        ? priceForMargin(costCents: newCostCents, marginBp: was, gstFree: p.gstFree)
        : null;
    final per = p.soldByWeight ? '/kg' : '';
    final pct = p.costCents == 0 ? null : (newCostCents - p.costCents) * 1000 ~/ p.costCents;
    return AlertDialog(
      title: Text(up ? 'Cost went up' : 'Cost went down'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(p.name, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text('Cost ${formatCents(p.costCents)}$per → ${formatCents(newCostCents)}$per'
              '${pct == null ? '' : ' (${pct > 0 ? '+' : ''}${(pct / 10).toStringAsFixed(1)}%)'}',
              key: const Key('cost-change')),
          Text('Profit at ${formatCents(p.priceCents)}$per: ${formatBasisPoints(was)} → ${formatBasisPoints(now)}',
              key: const Key('cost-margin'),
              style: TextStyle(color: now != null && now < 0 ? lossColor : null)),
          if (suggest != null && suggest > p.priceCents) ...[
            const SizedBox(height: 8),
            Text('To keep ${formatBasisPoints(was)} profit, sell at ${formatCents(suggest)}$per.', key: const Key('cost-suggest')),
          ],
        ]),
      ),
      actions: [
        TextButton(
            key: const Key('cost-keep'),
            onPressed: () => Navigator.of(context).pop(),
            child: Text('Keep ${formatCents(p.priceCents)}')),
        if (suggest != null && suggest > p.priceCents)
          FilledButton(
              key: const Key('cost-reprice'),
              onPressed: () => Navigator.of(context).pop(suggest),
              child: Text('Sell at ${formatCents(suggest)}')),
      ],
    );
  }
}
