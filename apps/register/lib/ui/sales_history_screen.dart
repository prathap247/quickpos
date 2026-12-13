import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../data/sale_repository.dart';
import '../domain/refund.dart';
import '../domain/sale.dart';
import '../receipt/receipt_builder.dart';
import '../services.dart';
import 'return_screen.dart';
import 'shift_gate.dart';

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

  Future<void> _load() async {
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
      appBar: AppBar(title: const Text('Sales')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            key: const Key('sales-search'),
            controller: _search,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Receipt number (leave empty for recent sales)',
            ),
            onChanged: (_) => _load(),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _sales.isEmpty
                  ? const Center(child: Text('No sales found'))
                  : ListView.separated(
                      itemCount: _sales.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final s = _sales[i];
                        return ListTile(
                          key: Key('sale-${s.number}'),
                          leading: Icon(s.isRefund ? Icons.undo : Icons.receipt_long_outlined),
                          title: Text('${s.isRefund ? 'Refund' : 'Sale'} ${s.number}'),
                          subtitle: Text(_when(s.createdAt)),
                          trailing: Text(formatCents(s.totalCents), style: t.titleMedium),
                          onTap: () async {
                            await Navigator.of(context).push(MaterialPageRoute(
                                builder: (_) => SaleDetailScreen(
                                    services: widget.services, saleId: s.id, session: widget.session)));
                            _load();
                          },
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}

/// One sale's receipt, with Reprint and Return items.
class SaleDetailScreen extends StatefulWidget {
  const SaleDetailScreen({super.key, required this.services, required this.saleId, this.session});
  final RegisterServices services;
  final String saleId;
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
    final doc = ReceiptBuilder(widget.services.store).build(_sale!, originalNumber: _originalNumber, copy: true);
    try {
      await widget.services.hardware.printer.print(doc);
    } catch (e) {
      debugPrint('hardware: $e');
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Receipt copy printed')));
  }

  @override
  Widget build(BuildContext context) {
    final s = _sale;
    if (s == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    final canReturn = !s.isRefund && ReturnRequest(s, alreadyReturned: _returned).anyReturnable;
    final receipt = ReceiptBuilder(widget.services.store).build(s, originalNumber: _originalNumber);
    final returnedAny = _returned.values.any((q) => q > 0);
    return Scaffold(
      appBar: AppBar(title: Text('${s.isRefund ? 'Refund' : 'Sale'} ${s.number}')),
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
                        child: Text(receipt.lines.join('\n'),
                            key: const Key('sale-receipt'),
                            style: const TextStyle(
                                fontFamily: 'monospace',
                                fontFamilyFallback: ['Courier New', 'Courier'],
                                fontSize: 13,
                                height: 1.3)),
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
