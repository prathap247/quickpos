import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../core/money.dart';
import '../domain/basket.dart';
import '../domain/product.dart';
import '../domain/sale.dart';
import '../receipt/receipt_builder.dart';
import '../services.dart';
import 'line_edit_dialog.dart';
import 'payment_screen.dart';
import 'product_edit_screen.dart';
import 'products_screen.dart';
import 'sales_history_screen.dart';
import 'shift_gate.dart';
import 'staff_screen.dart';
import 'stock_screen.dart';
import 'sync_screen.dart';
import 'theme.dart';

/// The selling screen: search or scan on the left, basket on the right.
/// On narrow screens (phones, portrait tablets) the basket sits below.
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({
    super.key,
    required this.services,
    this.basket,
    this.session,
  });

  final RegisterServices services;
  /// Injected in tests; the screen makes its own otherwise.
  final Basket? basket;

  /// Who is selling and their shift. Null in some widget tests.
  final RegisterSession? session;

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  late final Basket _basket = widget.basket ?? Basket();
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  List<Product> _results = const [];
  bool _showProfit = true;
  StreamSubscription<String>? _scanSub;
  Timer? _debounce;
  int _searchSeq = 0;

  @override
  void initState() {
    super.initState();
    _scanSub = widget.services.hardware.scanner.scans.listen(_handleCode);
    _search('');
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _debounce?.cancel();
    _query.dispose();
    _queryFocus.dispose();
    if (widget.basket == null) _basket.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    final seq = ++_searchSeq;
    final r = await widget.services.products.search(q);
    if (mounted && seq == _searchSeq) setState(() => _results = r);
  }

  void _onQueryChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), () => _search(q));
  }

  /// Enter in the search box: a scanner typing a barcode, or a cashier
  /// picking the only match.
  Future<void> _handleCode(String code) async {
    final text = code.trim();
    if (text.isEmpty) return;
    final byBarcode = await widget.services.products.findByBarcode(text);
    final product = byBarcode ??
        (_results.length == 1 && _query.text.trim() == text
            ? _results.first
            : null);
    if (!mounted) return;
    if (product == null) {
      final looksLikeBarcode = RegExp(r'^[0-9]{6,14}$').hasMatch(text);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('No product for "$text"'),
          action: looksLikeBarcode
              ? SnackBarAction(label: 'Add product', onPressed: () => _addProduct(text))
              : null,
        ));
      _queryFocus.requestFocus();
      return;
    }
    _add(product);
  }

  /// An unknown barcode was scanned: create the product, then sell it.
  Future<void> _addProduct(String barcode) async {
    final p = await Navigator.of(context).push<Product>(MaterialPageRoute(
      builder: (_) => ProductEditScreen(
        repo: widget.services.products,
        newId: const Uuid().v7,
        barcode: barcode,
      ),
    ));
    if (p != null) {
      _add(p);
    } else {
      _queryFocus.requestFocus();
    }
  }

  void _add(Product p) {
    _basket.add(p);
    _query.clear();
    _search('');
    _queryFocus.requestFocus();
  }

  Future<void> _editLine(BasketLine line) async {
    final edit = await showDialog<LineEdit>(
      context: context,
      builder: (_) => LineEditDialog(line: line),
    );
    if (edit != null) {
      if (edit.quantity == 0) {
        _basket.remove(line.lineId);
      } else {
        _basket.setQuantity(line.lineId, edit.quantity);
        _basket.setUnitPrice(line.lineId, edit.unitPriceCents);
      }
    }
    _queryFocus.requestFocus();
  }

  Future<void> _pay() async {
    if (_basket.isEmpty) return;
    final svc = widget.services;
    final sale = await Navigator.of(context).push<CompletedSale>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PaymentScreen(
          totalCents: _basket.totalCents,
          terminal: svc.hardware.terminal,
          newId: svc.newId,
          onComplete: (plan) async {
            final s = svc.checkout.sale(_basket, plan,
                number: await svc.sales.nextNumber(),
                shiftId: widget.session?.shift.id);
            await svc.sales.save(s);
            svc.sync?.nudge();
            final receipt = ReceiptBuilder(svc.store).build(s);
            // A printer or drawer fault must never lose a saved sale.
            try {
              if (s.payments.any((p) => p.inDrawer)) await svc.hardware.drawer.open();
              await svc.hardware.printer.print(receipt);
            } catch (e) {
              debugPrint('hardware: $e');
            }
            return (s, receipt);
          },
        ),
      ),
    );
    if (sale != null) {
      _basket.clear();
      _query.clear();
      _search('');
    }
    _queryFocus.requestFocus();
  }

  Widget _staffMenu(RegisterSession session) {
    final staffRepo = widget.services.staff;
    return PopupMenuButton<String>(
      key: const Key('staff-menu'),
      tooltip: 'Shift',
      onSelected: (v) async {
        switch (v) {
          case 'lock':
            session.onLock();
          case 'end':
            session.onEndShift();
          case 'staff':
            await Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => StaffScreen(repo: staffRepo!, me: session.staff, newId: widget.services.newId)));
            _queryFocus.requestFocus();
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'lock', key: Key('menu-lock'), child: ListTile(leading: Icon(Icons.lock_outline), title: Text('Lock'))),
        if (staffRepo != null && session.staff.role.canManage)
          const PopupMenuItem(value: 'staff', key: Key('menu-staff'), child: ListTile(leading: Icon(Icons.group_outlined), title: Text('Staff'))),
        const PopupMenuItem(value: 'end', key: Key('menu-end-shift'), child: ListTile(leading: Icon(Icons.logout), title: Text('End shift'))),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.account_circle_outlined),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 96),
            child: Text(session.staff.name, overflow: TextOverflow.ellipsis),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('QuickPOS'),
        actions: [
          if (widget.services.sync != null) SyncIndicator(services: widget.services, session: widget.session),
          IconButton(
            key: const Key('open-sales'),
            tooltip: 'Sales and returns',
            icon: const Icon(Icons.receipt_long_outlined),
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => SalesHistoryScreen(services: widget.services, session: widget.session)));
              _queryFocus.requestFocus();
            },
          ),
          IconButton(
            key: const Key('open-products'),
            tooltip: 'Products',
            icon: const Icon(Icons.inventory_2_outlined),
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ProductsScreen(services: widget.services)));
              _search(_query.text);
              _queryFocus.requestFocus();
            },
          ),
          if (widget.services.stock != null)
            IconButton(
              key: const Key('open-stock'),
              tooltip: 'Stock',
              icon: const Icon(Icons.warehouse_outlined),
              onPressed: () async {
                await Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => StockScreen(services: widget.services, session: widget.session)));
                _queryFocus.requestFocus();
              },
            ),
          if (widget.session != null) _staffMenu(widget.session!),
          Row(children: [
            // Phones have no room for the label; the switch keeps its tooltip.
            if (MediaQuery.sizeOf(context).width >= 600) const Text('Show profit'),
            Switch(
              key: const Key('show-profit'),
              value: _showProfit,
              onChanged: (v) => setState(() => _showProfit = v),
            ),
          ]),
          const SizedBox(width: 8),
        ],
      ),
      body: LayoutBuilder(builder: (context, c) {
        final wide = c.maxWidth >= 900;
        final catalogue = _CataloguePane(
          query: _query,
          focus: _queryFocus,
          results: _results,
          onChanged: _onQueryChanged,
          onSubmitted: _handleCode,
          onTap: _add,
          showProfit: _showProfit,
        );
        final basket = ListenableBuilder(
          listenable: _basket,
          builder: (_, _) => _BasketPane(
            basket: _basket,
            onPay: _pay,
            showProfit: _showProfit,
            onTapLine: _editLine,
          ),
        );
        return wide
            ? Row(children: [
                Expanded(flex: 3, child: catalogue),
                const VerticalDivider(width: 1),
                SizedBox(width: (c.maxWidth * 0.4).clamp(380, 560), child: basket),
              ])
            : Column(children: [
                Expanded(flex: 4, child: catalogue),
                const Divider(height: 1),
                Expanded(flex: 5, child: basket),
              ]);
      }),
    );
  }
}

class _CataloguePane extends StatelessWidget {
  const _CataloguePane({
    required this.query,
    required this.focus,
    required this.results,
    required this.onChanged,
    required this.onSubmitted,
    required this.onTap,
    required this.showProfit,
  });

  final TextEditingController query;
  final FocusNode focus;
  final List<Product> results;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<Product> onTap;
  final bool showProfit;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(children: [
        TextField(
          key: const Key('search-field'),
          controller: query,
          focusNode: focus,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.qr_code_scanner),
            hintText: 'Scan a barcode or type a product name',
          ),
          onChanged: onChanged,
          onSubmitted: onSubmitted,
        ),
        const SizedBox(height: 12),
        Expanded(
          child: results.isEmpty
              ? const Center(child: Text('No matching products'))
              : GridView.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 220,
                    mainAxisExtent: 112,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemCount: results.length,
                  itemBuilder: (_, i) => _ProductTile(
                    product: results[i],
                    showProfit: showProfit,
                    onTap: () => onTap(results[i]),
                  ),
                ),
        ),
      ]),
    );
  }
}

class _ProductTile extends StatelessWidget {
  const _ProductTile(
      {required this.product, required this.showProfit, required this.onTap});
  final Product product;
  final bool showProfit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final p = product;
    final m = marginBasisPoints(
        priceCents: p.priceCents, costCents: p.costCents, gstFree: p.gstFree);
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: InkWell(
        key: Key('product-${p.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(p.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleSmall),
              const Spacer(),
              Row(children: [
                Text(formatCents(p.priceCents), style: t.titleMedium),
                const SizedBox(width: 6),
                if (showProfit)
                  Expanded(
                    child: Text(formatBasisPoints(m),
                        textAlign: TextAlign.end,
                        maxLines: 1,
                        overflow: TextOverflow.fade,
                        softWrap: false,
                        style: t.labelMedium?.copyWith(
                            color: (m ?? 0) < 0 ? lossColor : profitColor)),
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

class _BasketPane extends StatelessWidget {
  const _BasketPane(
      {required this.basket,
      required this.showProfit,
      required this.onTapLine,
      required this.onPay});
  final Basket basket;
  final VoidCallback onPay;
  final bool showProfit;
  final ValueChanged<BasketLine> onTapLine;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final lines = basket.lines;
    return Column(children: [
      Expanded(
        child: lines.isEmpty
            ? const Center(child: Text('Basket is empty. Scan an item to start.'))
            : ListView.separated(
                itemCount: lines.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) => _LineTile(
                  line: lines[i],
                  showProfit: showProfit,
                  onTap: () => onTapLine(lines[i]),
                ),
              ),
      ),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(children: [
          if (showProfit)
            _row(context, 'Cost ${formatCents(basket.costCents)}',
                'Profit ${formatCents(basket.profitCents)} · ${formatBasisPoints(basket.marginBp)}',
                color: (basket.marginBp ?? 0) < 0 ? lossColor : profitColor),
          _row(context, '${basket.itemCount} items',
              'GST incl. ${formatCents(basket.gstCents)}'),
          const SizedBox(height: 4),
          Row(children: [
            Text('Total', style: t.headlineSmall),
            const Spacer(),
            Text(formatCents(basket.totalCents),
                key: const Key('basket-total'), style: t.headlineMedium),
          ]),
          if (basket.cashTotalCents != basket.totalCents)
            Align(
              alignment: Alignment.centerRight,
              child: Text('Cash ${formatCents(basket.cashTotalCents)}',
                  style: t.bodyMedium),
            ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: basket.isEmpty ? null : basket.clear,
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
                child: const Text('Clear'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: FilledButton(
                key: const Key('pay'),
                // Cash now; card terminal, transfer and delivery tenders in M4.
                onPressed: basket.isEmpty ? null : onPay,
                child: Text('Pay ${formatCents(basket.totalCents)}'),
              ),
            ),
          ]),
        ]),
      ),
    ]);
  }

  Widget _row(BuildContext context, String left, String right, {Color? color}) {
    final s = Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(children: [
        Flexible(child: Text(left, style: s, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(right,
              textAlign: TextAlign.end,
              overflow: TextOverflow.ellipsis,
              style: s?.copyWith(color: color)),
        ),
      ]),
    );
  }
}

class _LineTile extends StatelessWidget {
  const _LineTile(
      {required this.line, required this.showProfit, required this.onTap});
  final BasketLine line;
  final bool showProfit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final l = line;
    final m = l.marginBp;
    final profitStyle = t.bodySmall?.copyWith(
        color: l.belowCost ? lossColor : profitColor,
        fontWeight: FontWeight.w600);
    return ListTile(
      key: Key('line-${l.productId}'),
      onTap: onTap,
      title: Text(l.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${l.quantity} × ${formatCents(l.unitPriceCents)}'
              '${l.priceOverridden ? '  (was ${formatCents(l.shelfPriceCents)})' : ''}'),
          if (showProfit)
            Text(
              'Cost ${formatCents(l.costCents)} · Sell ${formatCents(l.unitPriceCents)} · '
              'Profit ${formatBasisPoints(m)}${l.belowCost ? ' · BELOW COST' : ''}',
              style: profitStyle,
            ),
        ],
      ),
      trailing: Text(formatCents(l.totalCents), style: t.titleMedium),
    );
  }
}
