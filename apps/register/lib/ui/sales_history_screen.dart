import 'package:material_ui/material_ui.dart';

import 'checkout_dialogs.dart';
import '../core/money.dart';
import '../data/sale_repository.dart';
import '../domain/refund.dart';
import '../domain/sale.dart';
import '../receipt/receipt_builder.dart';
import '../services.dart';
import '../sync/api_client.dart';
import 'return_screen.dart';
import 'shift_gate.dart';
import 'problems.dart';

String _when(DateTime t) => ReceiptBuilder.date(t);

/// Past sales on this register, newest first. Find one by receipt number,
/// view or reprint its receipt, or return items from it.
class SalesHistoryScreen extends StatefulWidget {
  const SalesHistoryScreen({super.key, required this.services, this.session});
  final RegisterServices services;
  final RegisterSession? session;

  @override
  State<SalesHistoryScreen> createState() => _SalesHistoryScreenState();
}

class _SalesHistoryScreenState extends State<SalesHistoryScreen> {
  final _search = TextEditingController();
  List<SaleSummary> _sales = const [];
  bool _loading = true;

  /// Bills with the typed number on other tills, once looked up.
  List<RemoteBill>? _other;
  bool _looking = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _lookOtherTills() async {
    final n = int.tryParse(_search.text.trim());
    final sync = widget.services.sync;
    if (n == null || sync == null || _looking) return;
    setState(() => _looking = true);
    try {
      final mine = widget.services.registerId;
      final found = await sync.lookupBills(n, registerId: mine);
      if (!mounted) return;
      setState(() => _other = [for (final b in found ?? const <RemoteBill>[]) if (b.sale.registerId != mine) b]);
      if (found == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('This till is not connected to the server, so other tills cannot be searched.')));
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not search other tills. Check the internet and try again. ($e)')));
      }
    } finally {
      if (mounted) setState(() => _looking = false);
    }
  }

  Future<void> _load() async {
    _other = null;
    final n = int.tryParse(_search.text.trim());
    final r = await widget.services.sales.recent(limit: 100, number: n);
    if (mounted) {
      setState(() {
        _sales = r;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Bills')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            key: const Key('sales-search'),
            controller: _search,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: MediaQuery.sizeOf(context).width < 600 ? 'Bill number' : 'Bill number (leave empty for recent bills)',
            ),
            onChanged: (_) => _load(),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(children: [
                  if (_sales.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No bills found on this till'))),
                  for (final s in _sales) ...[
                    ListTile(
                      key: Key('sale-${s.number}'),
                      leading: Icon(s.isRefund ? Icons.undo : Icons.receipt_long_outlined),
                      title: Text('${s.isRefund ? 'Refund' : 'Bill'} ${s.number}'),
                      subtitle: Text(_when(s.createdAt)),
                      trailing: Text(formatCents(s.totalCents), style: t.titleMedium),
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => SaleDetailScreen(services: widget.services, saleId: s.id, session: widget.session)));
                        _load();
                      },
                    ),
                    const Divider(height: 1),
                  ],
                  if (int.tryParse(_search.text.trim()) != null && widget.services.sync != null) ...[
                    if (_other == null)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: OutlinedButton.icon(
                          key: const Key('search-other-tills'),
                          onPressed: _looking ? null : _lookOtherTills,
                          icon: _looking
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.cloud_outlined),
                          label: Text('Bill sold on another till? Search all tills for ${_search.text.trim()}'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                        ),
                      )
                    else ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                        child: Text(_other!.isEmpty ? 'No bill ${_search.text.trim()} on other tills' : 'On other tills',
                            style: t.titleSmall),
                      ),
                      for (final b in _other!)
                        ListTile(
                          key: Key('other-sale-${b.sale.id}'),
                          leading: const Icon(Icons.point_of_sale_outlined),
                          title: Text('Bill ${b.sale.number} · ${b.tillName ?? 'another till'}'),
                          subtitle: Text([_when(b.sale.createdAt), if (b.sale.staffName != null) 'served by ${b.sale.staffName}'].join(' · ')),
                          trailing: Text(formatCents(b.sale.totalCents), style: t.titleMedium),
                          onTap: () => Navigator.of(context).push(MaterialPageRoute(
                              builder: (_) => SaleDetailScreen(
                                  services: widget.services, saleId: b.sale.id, remote: b, session: widget.session))),
                        ),
                    ],
                  ],
                ]),
        ),
      ]),
    );
  }
}

/// One sale's receipt, with Reprint and Return items.
class SaleDetailScreen extends StatefulWidget {
  const SaleDetailScreen({super.key, required this.services, required this.saleId, this.session, this.remote});
  final RegisterServices services;
  final String saleId;

  /// A bill from another till, fetched from the server.
  final RemoteBill? remote;
  final RegisterSession? session;

  @override
  State<SaleDetailScreen> createState() => _SaleDetailScreenState();
}

class _SaleDetailScreenState extends State<SaleDetailScreen> {
  CompletedSale? _sale;
  int? _originalNumber;
  Map<String, int> _returned = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final repo = widget.services.sales;
    final remote = widget.remote;
    if (remote != null) {
      // The server counts other tills' returns; this till counts its own.
      final here = await repo.returnedQuantities(remote.sale.id);
      if (mounted) {
        setState(() {
          _sale = remote.sale;
          _returned = {
            for (final k in {...remote.returned.keys, ...here.keys}) k: (remote.returned[k] ?? 0) + (here[k] ?? 0)
          };
        });
      }
      return;
    }
    final s = await repo.byId(widget.saleId);
    if (s == null) return;
    final original = s.originalSaleId == null ? null : await repo.byId(s.originalSaleId!);
    final returned = s.isRefund ? const <String, int>{} : await repo.returnedQuantities(s.id);
    if (mounted) {
      setState(() {
        _sale = s;
        _originalNumber = original?.number;
        _returned = returned;
      });
    }
  }

  Future<void> _reprint() async {
    final doc = widget.services.receipts.build(_sale!, originalNumber: _originalNumber, copy: true);
    final ok = await widget.services.hardware.tryPrint(doc);
    if (mounted) tellCashier(ok ? 'Receipt copy printed' : printerProblem, context: context, error: !ok);
  }

  @override
  Widget build(BuildContext context) {
    final s = _sale;
    if (s == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    final canReturn = !s.isRefund && ReturnRequest(s, alreadyReturned: _returned).anyReturnable;
    final receipt = widget.services.receipts.build(s, originalNumber: _originalNumber);
    final returnedAny = _returned.values.any((q) => q > 0);
    return Scaffold(
      appBar: AppBar(title: Text('${s.isRefund ? 'Refund' : 'Bill'} ${s.number}')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (returnedAny)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(canReturn ? 'Some items have been returned.' : 'All items have been returned.',
                        key: const Key('returned-note')),
                  ),
                Expanded(
                  child: Card.outlined(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.topLeft,
                        child: ReceiptView(receipt, textKey: const Key('sale-receipt')),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('reprint'),
                      onPressed: _reprint,
                      icon: const Icon(Icons.print_outlined),
                      label: const Text('Reprint'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                    ),
                  ),
                  if (!s.isRefund) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('return-items'),
                        onPressed: canReturn
                            ? () async {
                                final done = await Navigator.of(context).push<bool>(MaterialPageRoute(
                                    builder: (_) => ReturnScreen(
                                        services: widget.services,
                                        sale: s,
                                        alreadyReturned: _returned,
                                        session: widget.session)));
                                if (done == true) _load();
                              }
                            : null,
                        icon: const Icon(Icons.undo),
                        label: const Text('Return items'),
                      ),
                    ),
                  ],
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
