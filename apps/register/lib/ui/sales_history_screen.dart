import 'package:material_ui/material_ui.dart';

import 'checkout_dialogs.dart';
import '../core/money.dart';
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

/// Which days the bills list shows.
enum BillDays {
  today('Today'),
  yesterday('Yesterday'),
  week('Last 7 days'),
  pick('Pick dates');

  const BillDays(this.label);
  final String label;
}

class _SalesHistoryScreenState extends State<SalesHistoryScreen> {
  final _search = TextEditingController();
  List<CompletedSale> _sales = const [];
  bool _loading = true;
  var _days = BillDays.today;
  DateTimeRange? _picked;
  Tender? _tender;

  /// null: bills and refunds; false: bills only; true: refunds only.
  bool? _refunds;

  /// Bills with the typed number on other tills, once looked up.
  List<RemoteBill>? _other;
  bool _looking = false;
  int _seq = 0;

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
    final typed = parseBillNo(_search.text);
    final sync = widget.services.sync;
    if (typed == null || sync == null || _looking) return;
    final (lane, n) = typed;
    setState(() => _looking = true);
    try {
      final mine = widget.services.registerId;
      final found = await sync.lookupBills(n, registerId: mine);
      if (!mounted) return;
      setState(() => _other = [
            for (final b in found ?? const <RemoteBill>[])
              if (b.sale.registerId != mine && (lane == null || b.sale.lane == 0 || b.sale.lane == lane)) b
          ]);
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

  /// The days chosen, as local midnight to midnight.
  (DateTime, DateTime) get _span {
    final now = widget.services.clock();
    final today = DateTime(now.year, now.month, now.day);
    return switch (_days) {
      BillDays.today => (today, today.add(const Duration(days: 1))),
      BillDays.yesterday => (today.subtract(const Duration(days: 1)), today),
      BillDays.week => (today.subtract(const Duration(days: 6)), today.add(const Duration(days: 1))),
      BillDays.pick => (_picked?.start ?? today, (_picked?.end ?? today).add(const Duration(days: 1))),
    };
  }

  Future<void> _load() async {
    _other = null;
    final seq = ++_seq;
    final repo = widget.services.sales;
    final typed = parseBillNo(_search.text);
    List<CompletedSale> r;
    try {
      if (typed != null) {
        final (lane, n) = typed;
        r = [
          for (final s in await repo.recent(limit: 20, number: n))
            if (await repo.byId(s.id) case final full? when lane == null || full.lane == 0 || full.lane == lane) full,
        ];
      } else {
        final (from, to) = _span;
        r = await repo.between(from, to);
      }
    } catch (e) {
      if (mounted) tellCashier('Could not read the bills ($e).', context: context);
      r = const [];
    }
    if (mounted && seq == _seq) {
      setState(() {
        _sales = r;
        _loading = false;
      });
    }
  }

  List<CompletedSale> get _shown => [
        for (final s in _sales)
          if ((_refunds == null || s.isRefund == _refunds) && (_tender == null || s.payments.any((p) => p.tender == _tender))) s
      ];

  Future<void> _pickDates() async {
    final now = widget.services.clock();
    final r = await showDateRangePicker(
      context: context,
      firstDate: now.subtract(const Duration(days: 730)),
      lastDate: now,
      initialDateRange: _picked,
    );
    if (r == null) return;
    setState(() {
      _picked = r;
      _days = BillDays.pick;
    });
    _load();
  }

  Future<void> _reprint(CompletedSale s) async {
    final svc = widget.services;
    final original = s.originalSaleId == null ? null : await svc.sales.byId(s.originalSaleId!);
    final ok = await svc.hardware.tryPrint(svc.receipts.build(s, originalBill: original?.billLabel, copy: true));
    if (mounted) tellCashier(ok ? 'Copy of ${s.isRefund ? 'refund' : 'bill'} ${s.billLabel} printed' : printerProblem, context: context, error: !ok);
  }

  String _payLabel(CompletedSale s) => {for (final p in s.payments) if (!p.cashOut) p.label}.join(' + ');

  Widget _filters(BuildContext context) {
    String dates() {
      final p = _picked;
      if (_days != BillDays.pick || p == null) return _days.label;
      String d(DateTime t) => '${t.day}/${t.month}';
      return p.start == p.end ? d(p.start) : '${d(p.start)} to ${d(p.end)}';
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(children: [
        PopupMenuButton<BillDays>(
          key: const Key('bills-days'),
          tooltip: 'Days',
          onSelected: (d) {
            if (d == BillDays.pick) {
              _pickDates();
              return;
            }
            setState(() => _days = d);
            _load();
          },
          itemBuilder: (_) => [for (final d in BillDays.values) PopupMenuItem(value: d, key: Key('bills-days-${d.name}'), child: Text(d.label))],
          child: Chip(avatar: const Icon(Icons.calendar_today, size: 18), label: Text(dates())),
        ),
        const SizedBox(width: 8),
        PopupMenuButton<Tender?>(
          key: const Key('bills-tender'),
          tooltip: 'Paid by',
          onSelected: (t) => setState(() => _tender = t),
          itemBuilder: (_) => [
            const PopupMenuItem(value: null, child: Text('Any payment')),
            for (final t in Tender.values) PopupMenuItem(value: t, key: Key('bills-tender-${t.name}'), child: Text(t.label)),
          ],
          child: Chip(avatar: const Icon(Icons.payments_outlined, size: 18), label: Text(_tender?.label ?? 'Any payment')),
        ),
        const SizedBox(width: 8),
        SegmentedButton<bool?>(
          key: const Key('bills-status'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: null, label: Text('All')),
            ButtonSegment(value: false, label: Text('Bills', key: Key('bills-status-sales'))),
            ButtonSegment(value: true, label: Text('Refunds', key: Key('bills-status-refunds'))),
          ],
          selected: {_refunds},
          onSelectionChanged: (v) => setState(() => _refunds = v.first),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final shown = _shown;
    final searching = parseBillNo(_search.text) != null;
    final total = shown.fold(0, (a, s) => a + s.totalCents);
    return Scaffold(
      appBar: AppBar(title: const Text('Bills')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: TextField(
            key: const Key('sales-search'),
            controller: _search,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: MediaQuery.sizeOf(context).width < 600 ? 'Bill number' : 'Bill number (leave empty to list by day)',
            ),
            onChanged: (_) => _load(),
          ),
        ),
        if (!searching) _filters(context),
        if (!searching && !_loading)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('${shown.length} ${shown.length == 1 ? 'bill' : 'bills'} · ${formatCents(total)}',
                  key: const Key('bills-summary'), style: t.titleSmall),
            ),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(children: [
                  if (shown.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No bills found on this till'))),
                  for (final s in shown) ...[
                    ListTile(
                      key: Key('sale-${s.number}'),
                      leading: Icon(s.isRefund ? Icons.undo : s.isAccountPayment ? Icons.schedule : Icons.receipt_long_outlined),
                      title: Text('${s.isRefund ? 'Refund' : s.isAccountPayment ? 'Pay later payment' : 'Bill'} ${s.billLabel}'),
                      subtitle: Text([
                        _when(s.createdAt),
                        _payLabel(s),
                        if (s.memberName != null) s.memberName!,
                        if (s.staffName != null) s.staffName!,
                      ].where((x) => x.isNotEmpty).join(' · ')),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text(formatCents(s.isAccountPayment ? s.payments.first.amountCents : s.totalCents), style: t.titleMedium),
                        IconButton(
                          key: Key('reprint-${s.number}'),
                          tooltip: 'Reprint',
                          icon: const Icon(Icons.print_outlined),
                          onPressed: () => _reprint(s),
                        ),
                      ]),
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => SaleDetailScreen(services: widget.services, saleId: s.id, session: widget.session)));
                        _load();
                      },
                    ),
                    const Divider(height: 1),
                  ],
                  if (searching && widget.services.sync != null) ...[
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
                          title: Text('Bill ${b.sale.billLabel} · ${b.tillName ?? 'another till'}'),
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
  String? _originalBill;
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
        _originalBill = original?.billLabel;
        _returned = returned;
      });
    }
  }

  Future<void> _reprint() async {
    final doc = widget.services.receipts.build(_sale!, originalBill: _originalBill, copy: true);
    final ok = await widget.services.hardware.tryPrint(doc);
    if (mounted) tellCashier(ok ? 'Receipt copy printed' : printerProblem, context: context, error: !ok);
  }

  @override
  Widget build(BuildContext context) {
    final s = _sale;
    if (s == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    final canReturn = !s.isRefund && ReturnRequest(s, alreadyReturned: _returned).anyReturnable;
    final receipt = widget.services.receipts.build(s, originalBill: _originalBill);
    final returnedAny = _returned.values.any((q) => q > 0);
    return Scaffold(
      appBar: AppBar(title: Text('${s.isRefund ? 'Refund' : 'Bill'} ${s.billLabel}')),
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
