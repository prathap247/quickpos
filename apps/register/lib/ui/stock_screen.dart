import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/product.dart';
import '../domain/stock.dart';
import '../data/stock_repository.dart';
import '../services.dart';
import 'manager_approval.dart';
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
  }

  @override
  void dispose() {
    _query.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final items = await s.products.search(_query.text, limit: 200);
    final onHand = await s.stock!.onHand(items.map((p) => p.id));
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

  Future<void> _open(Product p) async {
    final now = (await s.stock!.onHand([p.id]))[p.id] ?? 0;
    if (!mounted) return;
    final entry = await showDialog<_Entry>(
      context: context,
      builder: (_) => _EntryDialog(product: p, onHand: now, mode: _mode),
    );
    if (entry == null) return;
    final who = _mode == StockMode.receive ? widget.session?.staff.name : (_approvedBy ?? widget.session?.staff.name);
    final reason = switch (_mode) {
      StockMode.receive => StockReason.receive,
      StockMode.adjust => StockReason.adjust,
      StockMode.count => StockReason.stocktake,
    };
    final qty = _mode == StockMode.count ? entry.quantity - now : entry.quantity;
    if (qty != 0) {
      await s.stock!.record(StockMove(
        id: s.newId(),
        productId: p.id,
        quantity: qty,
        reason: reason,
        note: entry.note,
        staffName: (who == null || who.isEmpty) ? null : who,
        unitCostCents: entry.unitCostCents,
        createdAt: s.clock(),
      ));
    }
    if (entry.unitCostCents != null && entry.unitCostCents != p.costCents) {
      await s.products.upsertAll([p.copyWith(costCents: entry.unitCostCents)]);
    }
    s.sync?.nudge();
    if (!mounted) return;
    final msg = qty == 0
        ? '${p.name}: count matches, nothing changed'
        : '${p.name}: ${qty > 0 ? '+' : ''}$qty, now ${now + qty} on hand';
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
      appBar: AppBar(title: const Text('Stock')),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          child: SegmentedButton<StockMode>(
            key: const Key('stock-mode'),
            segments: [
              for (final m in StockMode.values)
                ButtonSegment(value: m, icon: Icon(m.icon), label: Text(m.label, key: Key('stock-mode-${m.name}'))),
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
          final low = isLow(n, p.reorderAt, _lowDefault);
          return ListTile(
            key: Key('stock-row-${p.id}'),
            onTap: () => _open(p),
            title: Text(p.name),
            subtitle: Text(p.barcodes.isNotEmpty ? p.barcodes.first : 'No barcode'),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('$n', key: Key('on-hand-${p.id}'),
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(color: n <= 0 ? lossColor : (low ? lowStockColor : null))),
                Text(n <= 0 ? 'out of stock' : (low ? 'running low' : 'on hand'),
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
  const _Entry(this.quantity, {this.note, this.unitCostCents});

  /// Receive and adjust: the change. Count: the number counted.
  final int quantity;
  final String? note;
  final int? unitCostCents;
}

class _EntryDialog extends StatefulWidget {
  const _EntryDialog({required this.product, required this.onHand, required this.mode});
  final Product product;
  final int onHand;
  final StockMode mode;

  @override
  State<_EntryDialog> createState() => _EntryDialogState();
}

class _EntryDialogState extends State<_EntryDialog> {
  final _qty = TextEditingController();
  late final _cost = TextEditingController(text: (widget.product.costCents / 100).toStringAsFixed(2));
  String _note = adjustNotes.first;
  String? _error;

  @override
  void dispose() {
    _qty.dispose();
    _cost.dispose();
    super.dispose();
  }

  void _save() {
    final n = int.tryParse(_qty.text.trim());
    final count = widget.mode == StockMode.count;
    if (n == null || n < 0 || (!count && n == 0) || n > 1000000) {
      setState(() => _error = count ? 'Enter how many are on the shelf (0 or more)' : 'Enter a quantity above 0');
      return;
    }
    switch (widget.mode) {
      case StockMode.receive:
        final cost = parseDollars(_cost.text);
        if (cost == null) {
          setState(() => _error = 'Enter the cost per unit, like 2.50');
          return;
        }
        Navigator.of(context).pop(_Entry(n, unitCostCents: cost));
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
    final counted = int.tryParse(_qty.text.trim());
    return AlertDialog(
      title: Text(p.name),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('On hand now: ${widget.onHand}', key: const Key('entry-on-hand')),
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
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: switch (widget.mode) {
                StockMode.receive => 'Quantity received',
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
              decoration: const InputDecoration(labelText: 'Cost per unit (ex GST)', prefixText: '\$'),
              onSubmitted: (_) => _save(),
            ),
          ],
          if (widget.mode == StockMode.count && counted != null) ...[
            const SizedBox(height: 8),
            Text(
              counted == widget.onHand
                  ? 'Matches the system'
                  : 'Difference ${counted - widget.onHand > 0 ? '+' : ''}${counted - widget.onHand}',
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
