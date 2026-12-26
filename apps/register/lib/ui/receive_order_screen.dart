import 'package:material_ui/material_ui.dart';

import '../domain/best_before.dart';
import '../services.dart';
import '../sync/api_client.dart';
import 'camera_scan.dart';

/// Supplier orders sent from the owner site, waiting for their delivery.
/// Pick one, scan each item as it comes off the truck, then book it in.
class ReceiveOrderScreen extends StatefulWidget {
  const ReceiveOrderScreen({super.key, required this.services, this.staffName});
  final RegisterServices services;
  final String? staffName;

  @override
  State<ReceiveOrderScreen> createState() => _ReceiveOrderScreenState();
}

class _ReceiveOrderScreenState extends State<ReceiveOrderScreen> {
  List<OpenOrder>? _orders;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final orders = await widget.services.sync?.openOrders();
      if (!mounted) return;
      setState(() {
        _orders = orders ?? const [];
        if (orders == null) _error = 'Connect this till to the server to see supplier orders.';
      });
    } on Exception catch (e) {
      if (mounted) setState(() => _error = 'Could not load orders. Check the internet connection. ($e)');
    }
  }

  @override
  Widget build(BuildContext context) {
    final orders = _orders;
    return Scaffold(
      appBar: AppBar(title: const Text('Supplier orders'), actions: [
        IconButton(key: const Key('orders-refresh'), tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load),
      ]),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!, textAlign: TextAlign.center)))
          : orders == null
              ? const Center(child: CircularProgressIndicator())
              : orders.isEmpty
                  ? const Center(
                      child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('No orders waiting. Orders sent to suppliers on the owner site show here.',
                          textAlign: TextAlign.center),
                    ))
                  : ListView(children: [
                      for (final o in orders)
                        ListTile(
                          key: Key('order-${o.id}'),
                          leading: const Icon(Icons.local_shipping_outlined),
                          title: Text('Order ${o.number} · ${o.supplier}'),
                          subtitle: Text('${o.lines.length} products${o.orderedOn == null ? '' : ' · ordered ${o.orderedOn}'}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () async {
                            final done = await Navigator.of(context).push<bool>(MaterialPageRoute(
                                builder: (_) => ReceiveOneOrderScreen(
                                    services: widget.services, order: o, staffName: widget.staffName)));
                            if (done == true) await _load();
                          },
                        ),
                    ]),
    );
  }
}

/// One order: every line starts at zero; each scan adds one. Quantities can
/// be typed too, and "All arrived" fills in what was ordered.
class ReceiveOneOrderScreen extends StatefulWidget {
  const ReceiveOneOrderScreen({super.key, required this.services, required this.order, this.staffName});
  final RegisterServices services;
  final OpenOrder order;
  final String? staffName;

  @override
  State<ReceiveOneOrderScreen> createState() => _ReceiveOneOrderScreenState();
}

class _ReceiveOneOrderScreenState extends State<ReceiveOneOrderScreen> {
  final _scan = TextEditingController();
  final _scanFocus = FocusNode();
  late final Map<String, int> _got = {for (final l in widget.order.lines) l.lineId: 0};

  /// Best-before dates by line id, when entered.
  final Map<String, DateTime> _expires = {};
  String? _message;
  bool _saving = false;

  @override
  void dispose() {
    _scan.dispose();
    _scanFocus.dispose();
    super.dispose();
  }

  OpenOrderLine? _lineFor(String code) {
    final c = code.trim();
    if (c.isEmpty) return null;
    for (final l in widget.order.lines) {
      if (l.barcodes.contains(c)) return l;
    }
    // Barcodes saved without leading zeros (or with them) still match.
    final bare = c.replaceFirst(RegExp(r'^0+'), '');
    for (final l in widget.order.lines) {
      if (l.barcodes.any((b) => b.replaceFirst(RegExp(r'^0+'), '') == bare)) return l;
    }
    final q = c.toLowerCase();
    final byName = widget.order.lines.where((l) => l.name.toLowerCase().contains(q)).toList();
    return byName.length == 1 ? byName.first : null;
  }

  void _submit(String code) {
    final line = _lineFor(code);
    setState(() {
      if (line == null) {
        _message = '"${code.trim()}" is not on this order.';
      } else {
        _got[line.lineId] = _got[line.lineId]! + 1;
        _message = '${line.name}: ${_got[line.lineId]} of ${line.quantity}';
      }
    });
    _scan.clear();
    _scanFocus.requestFocus();
  }

  Future<void> _setQty(OpenOrderLine l) async {
    final c = TextEditingController(text: '${_got[l.lineId]}');
    final had = _expires[l.lineId];
    final e = TextEditingController(text: had == null ? '' : '${had.day}/${had.month}/${had.year}');
    String? error;
    final v = await showDialog<(int, DateTime?)>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setInner) {
        void ok() {
          final n = int.tryParse(c.text.trim());
          if (n == null || n < 0 || n > 100000) return setInner(() => error = 'Enter how many arrived');
          DateTime? d;
          if (e.text.trim().isNotEmpty) {
            d = parseBestBefore(e.text, DateTime.now());
            if (d == null) return setInner(() => error = 'Enter the best-before date day first, like 12/1');
          }
          Navigator.of(ctx).pop((n, d));
        }

        final shown = e.text.trim().isEmpty ? null : parseBestBefore(e.text, DateTime.now());
        return AlertDialog(
          title: Text(l.name),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              key: const Key('receive-qty'),
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: 'Units arrived (ordered ${l.quantity})'),
              onSubmitted: (_) => ok(),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('receive-expires'),
              controller: e,
              keyboardType: TextInputType.datetime,
              decoration: InputDecoration(
                labelText: 'Best before (optional)',
                hintText: 'Day first, like 12/1',
                helperText: shown == null ? null : bestBeforeText(shown),
              ),
              onChanged: (_) => setInner(() => error = null),
              onSubmitted: (_) => ok(),
            ),
            if (error != null) ...[
              const SizedBox(height: 8),
              Text(error!, key: const Key('receive-error'), style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            ],
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            FilledButton(key: const Key('receive-qty-ok'), onPressed: ok, child: const Text('OK')),
          ],
        );
      }),
    );
    c.dispose();
    e.dispose();
    if (v != null) {
      setState(() {
        _got[l.lineId] = v.$1;
        if (v.$2 == null) {
          _expires.remove(l.lineId);
        } else {
          _expires[l.lineId] = v.$2!;
        }
      });
    }
    _scanFocus.requestFocus();
  }

  Future<void> _save() async {
    final total = _got.values.fold<int>(0, (a, b) => a + b);
    final short = widget.order.lines.where((l) => _got[l.lineId]! < l.quantity).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Book this delivery in?'),
        content: Text('$total units go into stock.'
            '${short > 0 ? ' $short ${short == 1 ? 'product is' : 'products are'} short of what was ordered.' : ''}'
            ' This can only be done once.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Back')),
          FilledButton(key: const Key('receive-confirm'), onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Book in')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await widget.services.sync!.receiveOrder(widget.order.id, _got,
          staffName: widget.staffName, expires: {for (final e in _expires.entries) e.key: bestBeforeIso(e.value)});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Order ${widget.order.number} received.')));
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (mounted) setState(() => _message = e.status == 409 ? 'This order was already received.' : 'Not saved: $e. Try again.');
    } on Exception catch (e) {
      if (mounted) setState(() => _message = 'Not saved: $e. Try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.order;
    return Scaffold(
      appBar: AppBar(title: Text('Order ${o.number} · ${o.supplier}'), actions: [
        TextButton(
          key: const Key('receive-all'),
          onPressed: () => setState(() {
            for (final l in o.lines) {
              _got[l.lineId] = l.quantity;
            }
            _message = 'Everything marked as arrived.';
          }),
          child: const Text('All arrived'),
        ),
      ]),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            key: const Key('receive-scan'),
            controller: _scan,
            focusNode: _scanFocus,
            autofocus: true,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.qr_code_scanner),
              hintText: 'Scan each item as it arrives',
              suffixIcon: cameraScanAvailable
                  ? IconButton(
                      tooltip: 'Scan with the camera',
                      icon: const Icon(Icons.photo_camera_outlined),
                      onPressed: () async {
                        final code = await scanWithCamera(context);
                        if (code != null && mounted) _submit(code);
                      },
                    )
                  : null,
            ),
            onSubmitted: _submit,
          ),
        ),
        if (_message != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(_message!, key: const Key('receive-message'), style: Theme.of(context).textTheme.titleMedium),
          ),
        Expanded(
          child: ListView(children: [
            for (final l in o.lines)
              ListTile(
                key: Key('receive-line-${l.lineId}'),
                title: Text(l.name),
                subtitle: Text('Ordered ${l.quantity}'
                    '${_expires[l.lineId] == null ? ' · tap to set best before' : ' · best before ${bestBeforeText(_expires[l.lineId]!)}'}'),
                trailing: Text('${_got[l.lineId]} / ${l.quantity}',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: _got[l.lineId]! == l.quantity
                          ? Colors.green.shade700
                          : _got[l.lineId]! > l.quantity
                              ? Colors.orange.shade800
                              : null,
                    )),
                onTap: () => _setQty(l),
              ),
          ]),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: FilledButton.icon(
              key: const Key('receive-save'),
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.inventory_2_outlined),
              label: const Text('Book delivery into stock'),
            ),
          ),
        ),
      ]),
    );
  }
}
