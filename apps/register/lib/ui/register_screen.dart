import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:uuid/uuid.dart';

import '../core/money.dart';
import '../data/parked_sale_repository.dart';
import '../data/sale_repository.dart';
import '../data/settings_repository.dart';
import '../domain/basket.dart';
import '../domain/offer.dart';
import '../domain/product.dart';
import '../domain/scale_barcode.dart';
import '../hardware/hardware.dart';
import '../domain/sale.dart';
import '../services.dart';
import 'checkout_dialogs.dart';
import 'more_menu.dart';
import 'payment_screen.dart';
import 'product_edit_screen.dart';
import 'products_screen.dart';
import 'sales_history_screen.dart';
import 'shift_gate.dart';
import 'staff_screen.dart';
import 'stock_screen.dart';
import 'sync_screen.dart';
import 'theme.dart';
import 'problems.dart';
import 'camera_scan.dart';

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
  late final Basket _basket = widget.basket ?? Basket(clock: widget.services.clock);
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  List<Product> _results = const [];
  List<String> _categories = const [];
  String? _category;

  /// Products with nothing on hand, tagged Sold out on the tiles. Only
  /// once the shop keeps stock on this till (something on hand or a
  /// delivery or count recorded), so shops that don't track stock never
  /// see it.
  Set<String> _soldOut = const {};
  bool _stockInUse = false;
  bool _showProfit = true;

  /// On a phone: 0 shows the products, 1 the basket.
  int _phoneTab = 0;
  StreamSubscription<String>? _scanSub;
  Timer? _debounce;
  int _searchSeq = 0;
  int _parkedCount = 0;
  bool _paying = false;
  int? _multiplier;
  List<Product> _quickKeys = const [];
  List<Product> _departments = const [];
  List<String> _recent = const [];
  DateTime? _doneShownUntil;
  Timer? _displayTimer;
  Timer? _idle;
  Duration? _autoLock;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _loadAutoLock();
    _scanSub = widget.services.hardware.scanner.scans.listen(_handleCode);
    widget.services.offers.changed.addListener(_loadOffers);
    widget.services.sync?.serverChanged.addListener(_serverChanged);
    _loadOffers();
    _countParked();
    _loadCategories();
    _loadQuickKeys();
    _loadDepartments();
    _loadRecent();
    _basket.addListener(_publishBasket);
    _publishBasket();
    _search('');
  }

  /// Department keys: products with the price typed at the till.
  Future<void> _loadDepartments() async {
    final all = await widget.services.products.search('', limit: 5000);
    if (mounted) setState(() => _departments = [for (final p in all) if (p.openPrice) p]);
  }

  static const _recentKey = 'recent_searches';

  Future<void> _loadRecent() async {
    final raw = await widget.services.settings.get(_recentKey);
    if (raw != null && mounted) setState(() => _recent = raw.split('\n').where((e) => e.isNotEmpty).toList());
  }

  /// Words typed to find a product the cashier then sold, newest first.
  void _remember(String typed) {
    final t = typed.trim();
    if (t.length < 2 || RegExp(r'^[0-9]+$').hasMatch(t)) return;
    final next = [t, ..._recent.where((r) => r.toLowerCase() != t.toLowerCase())].take(8).toList();
    setState(() => _recent = next);
    widget.services.settings.set(_recentKey, next.join('\n')).catchError((Object _) {});
  }

  void _useRecent(String q) {
    _query.text = q;
    _query.selection = TextSelection.collapsed(offset: q.length);
    _search(q);
    _queryFocus.requestFocus();
  }

  /// Phones and tablets without a scanner: read the barcode with the camera.
  Future<void> _cameraScan() async {
    final code = await scanWithCamera(context);
    if (code != null && mounted) await _handleCode(code);
    _queryFocus.requestFocus();
  }

  /// Keeps the customer display in step with the bill.
  void _publishBasket() {
    final svc = widget.services;
    final until = _doneShownUntil;
    if (_basket.isEmpty && until != null && svc.clock().isBefore(until)) return;
    _doneShownUntil = null;
    svc.hardware.display.show(DisplayState(
      phase: _basket.isEmpty ? DisplayPhase.welcome : DisplayPhase.basket,
      storeName: svc.store.name,
      lines: [
        for (final l in _basket.lines)
          DisplayLine(l.name, l.quantity, l.totalCents,
              note: l.dealNote ?? (l.notePrivate || l.priceNote == null ? null : l.priceNote)),
      ],
      totalCents: _basket.totalCents,
      savingCents: _basket.savingCents,
      memberName: _basket.member?.name,
    ));
  }

  void _publishPaying(int leftCents) {
    final svc = widget.services;
    svc.hardware.display.show(DisplayState(
      phase: DisplayPhase.paying,
      storeName: svc.store.name,
      lines: [for (final l in _basket.lines) DisplayLine(l.name, l.quantity, l.totalCents)],
      totalCents: _basket.totalCents,
      savingCents: _basket.savingCents,
      memberName: _basket.member?.name,
      leftCents: leftCents,
    ));
  }

  /// The change and the receipt QR stay up for the customer for a while,
  /// until the next item is scanned.
  Future<String?> _publishDone(CompletedSale sale) async {
    final svc = widget.services;
    final url = await svc.sync?.receiptUrl(sale.id, sale.receiptKey);
    _doneShownUntil = svc.clock().add(const Duration(seconds: 45));
    svc.hardware.display.show(DisplayState(
      phase: DisplayPhase.done,
      storeName: svc.store.name,
      totalCents: sale.totalCents,
      changeCents: sale.changeCents,
      cashOutCents: sale.cashOutCents,
      receiptUrl: url,
    ));
    _displayTimer?.cancel();
    _displayTimer = Timer(const Duration(seconds: 46), () {
      if (mounted) _publishBasket();
    });
    return url;
  }

  /// Sells a gift card, or tops one up, as a line on this bill.
  Future<void> _sellGiftCard() async {
    if (widget.services.sync == null) {
      tellCashier('Gift cards need this till connected to the server (Sync).', context: context);
      return;
    }
    final r = await askGiftCardSale(context);
    if (r != null) _basket.addGiftCard(r.code, r.amountCents);
    _queryFocus.requestFocus();
  }

  /// The items sold most around this hour over the last four weeks.
  Future<void> _loadQuickKeys() async {
    final svc = widget.services;
    final now = svc.clock();
    final ids = await svc.sales.topProductIds(since: now.subtract(const Duration(days: 28)), hour: now.hour);
    final products = <Product>[];
    for (final id in ids) {
      final p = await svc.products.byId(id);
      if (p != null) products.add(p);
    }
    if (mounted) setState(() => _quickKeys = products);
  }

  /// Offers change from the offers screen or a sync: re-price the basket.
  Future<void> _loadOffers() async {
    final offers = await widget.services.offers.all();
    if (!mounted) return;
    _basket.pricer = Pricer(offers);
    _basket.reprice();
  }

  Future<void> _countParked() async {
    final n = (await widget.services.parked.all()).length;
    if (mounted) setState(() => _parkedCount = n);
  }

  Future<void> _member() async {
    final svc = widget.services;
    final choice = await showDialog<MemberChoice>(
        context: context,
        builder: (_) => MemberDialog(repo: svc.members, newId: svc.newId, current: _basket.member));
    switch (choice) {
      case PickMember(:final member):
        _basket.setMember(member);
      case RemoveMember():
        _basket.setMember(null);
      case null:
    }
    _queryFocus.requestFocus();
  }

  Future<void> _park() async {
    if (_basket.isEmpty) return;
    final label = await askParkLabel(context);
    if (label == null || !mounted) return _queryFocus.requestFocus();
    final svc = widget.services;
    try {
      await svc.parked.park(ParkedSale(
        id: svc.newId(),
        lines: _basket.lines,
        createdAt: svc.clock(),
        label: label.isEmpty ? null : label,
        staffName: widget.session?.staff.name,
        member: _basket.member,
        ageVerified: _basket.ageVerified,
        note: _basket.note,
        discount: _basket.billDiscount,
        roundOffCents: _basket.roundOffCents,
      ));
    } catch (e) {
      // The basket is only cleared once the parked copy is safely on disk.
      if (mounted) tellCashier('Could not park this sale ($e). It is still on screen.', context: context);
      return _queryFocus.requestFocus();
    }
    _basket.clear();
    await _countParked();
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Sale parked. Tap Recall to bring it back.')));
    }
    _queryFocus.requestFocus();
  }

  Future<void> _recall() async {
    final svc = widget.services;
    if (!_basket.isEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Finish or park the current sale first')));
      return;
    }
    final List<ParkedSale> parked;
    try {
      parked = await svc.parked.all();
    } catch (e) {
      if (mounted) tellCashier('Could not read the parked sales ($e). Try again.', context: context);
      return;
    }
    if (!mounted) return;
    final id = await pickParkedSale(context, parked);
    if (id != null) {
      ParkedSale? s;
      try {
        s = await svc.parked.take(id);
        if (s != null) {
          // Lines come back with their product so a member change re-prices them.
          final lines = <BasketLine>[];
          for (final l in s.lines) {
            final p = await svc.products.byId(l.productId);
            lines.add(p == null || !l.tracksStock
                ? l
                : l.isWeighed
                    ? (BasketLine.weighed(l.lineId, p,
                        grams: l.weightGrams!,
                        labelPriceCents: l.labelPriceCents,
                        perKg: PriceChoice(l.perKgCents ?? p.priceCents, l.priceNote))
                      ..unitPriceCents = l.unitPriceCents)
                    : (BasketLine.fromProduct(l.lineId, p, PriceChoice(l.autoPriceCents, l.priceNote))
                      ..quantity = l.quantity
                      ..unitPriceCents = l.unitPriceCents));
          }
          _basket.restore(lines, member: s.member, ageVerified: s.ageVerified, note: s.note, discount: s.discount, roundOffCents: s.roundOffCents);
        }
      } catch (e) {
        // Taken off the parked list but not back on the basket: park it again
        // so the customer's items are never lost.
        final lost = s;
        if (lost != null && _basket.isEmpty) await svc.parked.park(lost).catchError((Object _) {});
        if (mounted) tellCashier('Could not bring back the parked sale ($e). It is still parked; try again.', context: context);
      }
      await _countParked().catchError((Object _) {});
    }
    _queryFocus.requestFocus();
  }

  /// Locks the till after [autoLockMinutes] with no taps or keys, so a
  /// cashier who walks away does not leave it open. Never locks while a
  /// payment or another screen is open on top of the register.
  Future<void> _loadAutoLock() async {
    final m = await autoLockMinutes(widget.services);
    _autoLock = m == 0 || widget.session == null ? null : Duration(minutes: m);
    _activity();
  }

  void _activity() {
    _idle?.cancel();
    final d = _autoLock;
    if (d == null || !mounted) return;
    _idle = Timer(d, () {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        widget.session!.onLock();
      } else {
        _activity();
      }
    });
  }

  /// F1 exact cash, F2 card, F3 member, F4 park, F5 pay screen. Only while
  /// the sale screen is on top.
  bool _onKey(KeyEvent e) {
    _activity();
    if (e is! KeyDownEvent || !mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return false;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.f1) {
      _pay(quick: Tender.cash);
    } else if (k == LogicalKeyboardKey.f2) {
      _pay(quick: Tender.card);
    } else if (k == LogicalKeyboardKey.f3) {
      _member();
    } else if (k == LogicalKeyboardKey.f4) {
      _park();
    } else if (k == LogicalKeyboardKey.f5) {
      _pay();
    } else {
      return false;
    }
    return true;
  }

  @override
  void dispose() {
    _basket.removeListener(_publishBasket);
    _displayTimer?.cancel();
    _idle?.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    widget.services.offers.changed.removeListener(_loadOffers);
    widget.services.sync?.serverChanged.removeListener(_serverChanged);
    _scanSub?.cancel();
    _debounce?.cancel();
    _query.dispose();
    _queryFocus.dispose();
    if (widget.basket == null) _basket.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    final seq = ++_searchSeq;
    final cat = _category;
    final all = cat == null ? null : await widget.services.products.search(q, limit: 5000);
    final r = all == null ? await widget.services.products.search(q) : all.where((p) => (p.category ?? '').trim().toLowerCase() == cat!.toLowerCase()).take(120).toList();
    final stock = widget.services.stock;
    var out = const <String>{};
    if (stock != null && _stockInUse && r.isNotEmpty) {
      try {
        final ids = {for (final p in r) if (!p.openPrice) p.stockProductId};
        final have = await stock.onHand(ids);
        out = {for (final p in r) if (!p.openPrice && (have[p.stockProductId] ?? 0) <= 0) p.id};
      } catch (_) {
        // Tags are a hint; selling goes on without them.
      }
    }
    if (mounted && seq == _searchSeq) {
      setState(() {
        _results = r;
        _soldOut = out;
      });
    }
  }

  /// Something changed on the owner site (a price, a new product, a stock
  /// count): reload the product tiles, categories and Sold out tags.
  void _serverChanged() {
    _loadCategories();
    _search(_query.text);
  }

  /// The category chips over the product grid.
  Future<void> _loadCategories() async {
    final all = await widget.services.products.search('', limit: 5000);
    // "Dairy", "dairy " and "DAIRY" are one chip.
    final byKey = <String, String>{};
    for (final p in all) {
      final c = (p.category ?? '').trim();
      if (c.isNotEmpty) byKey.putIfAbsent(c.toLowerCase(), () => c);
    }
    final cats = byKey.values.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    if (mounted) setState(() => _categories = cats);
    final stock = widget.services.stock;
    if (stock != null && !_stockInUse) {
      try {
        final used = (await stock.recent(limit: 1)).isNotEmpty ||
            (await stock.onHand([for (final p in all) p.id])).values.any((q) => q > 0);
        if (used && mounted) {
          _stockInUse = true;
          _search(_query.text);
        }
      } catch (_) {}
    }
  }

  void _pickCategory(String? c) {
    setState(() => _category = c);
    _search(_query.text);
    _queryFocus.requestFocus();
  }

  static final _timesOnly = RegExp(r'^\s*(\d{1,3})\s*[*xX×]\s*$');
  static final _timesCode = RegExp(r'^\s*(\d{1,3})\s*[*xX×]\s*(\S.*)$');

  void _onQueryChanged(String q) {
    final m = _timesOnly.firstMatch(q);
    if (m != null) {
      final n = int.parse(m.group(1)!);
      setState(() => _multiplier = n > 1 ? n : null);
      return;
    }
    if (q.isEmpty && _multiplier != null) setState(() => _multiplier = null);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 120), () => _search(q));
  }

  /// Enter in the search box: a scanner typing a barcode, or a cashier
  /// picking the only match.
  Future<void> _handleCode(String code) async {
    var text = code.trim();
    final times = _timesCode.firstMatch(text);
    if (times != null) {
      final n = int.parse(times.group(1)!);
      _multiplier = n > 1 ? n : null;
      text = times.group(2)!.trim();
    }
    if (text.isEmpty || _timesOnly.hasMatch(text)) return;
    final products = widget.services.products;
    final byBarcode = await products.findByBarcode(text);
    // A price or weight label from a deli or produce scale.
    if (byBarcode == null) {
      final label = parseScaleLabel(text, ScaleLabelValue.parse(await widget.services.settings.get('scale_label')));
      if (label != null) {
        Product? item;
        for (final code in scaleItemCodes(label.itemCode)) {
          item ??= await products.findByBarcode(code);
        }
        if (!mounted) return;
        if (item != null && item.soldByWeight) {
          _query.clear();
          _search('');
          return _add(item, label: label);
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
              content: Text(item == null
                  ? 'No product with scale code ${label.itemCode}. Add the code as a barcode on a product sold by weight.'
                  : '${item.name} is not set as sold by weight.')));
        _queryFocus.requestFocus();
        return;
      }
    }
    final product = byBarcode ??
        (_results.length == 1 && _query.text.trim() == text
            ? _results.first
            : null);
    if (!mounted) return;
    if (product == null && _multiplier == null) {
      // A member card scanned, or a member's mobile typed, in the same box.
      final member = await widget.services.members.byCode(text);
      if (!mounted) return;
      if (member != null) {
        _basket.setMember(member);
        _query.clear();
        _search('');
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
              key: const Key('member-added'),
              duration: const Duration(seconds: 2),
              content: Text('Member ${member.name} added to this bill')));
        _queryFocus.requestFocus();
        return;
      }
    }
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

  Future<void> _add(Product p, {ScaleLabel? label}) async {
    _remember(_query.text);
    if (p.openPrice) return _addDepartment(p);
    // "6×" typed before a scan adds six at once (not for weighed items).
    final times = p.soldByWeight ? 1 : (_multiplier ?? 1);
    if (_multiplier != null) setState(() => _multiplier = null);
    final BasketLine line;
    if (p.soldByWeight) {
      final grams = label != null ? label.grams : await askWeight(context, p);
      if (label == null && grams == null) {
        _queryFocus.requestFocus();
        return;
      }
      try {
        line = _basket.addWeighed(p, grams: grams, labelPriceCents: label?.priceCents);
      } on ArgumentError {
        // A price label for an item with no per-kg price, or a zero weight.
        if (mounted) {
          tellCashier(
              'Could not work out the weight of ${p.name}. Check its price per kg on the product, or type the weight.',
              context: context);
        }
        _queryFocus.requestFocus();
        return;
      }
    } else {
      line = _basket.add(p);
      if (times > 1) _basket.setQuantity(line.lineId, line.quantity + times - 1);
    }
    _query.clear();
    _search('');
    // Every 18+ item asks, every time it is tapped or scanned (shop's rule).
    if (p.ageRestricted && mounted) {
      final ok = await _checkAge(p.name);
      if (ok) {
        // already marked on the basket
      } else if (line.quantity > times) {
        _basket.setQuantity(line.lineId, line.quantity - times);
      } else {
        _basket.remove(line.lineId);
      }
    }
    _queryFocus.requestFocus();
  }

  /// A department key: type the price, then it goes on the bill.
  Future<void> _addDepartment(Product p) async {
    final times = _multiplier ?? 1;
    if (_multiplier != null) setState(() => _multiplier = null);
    final cents = await askOpenPrice(context, p);
    _query.clear();
    _search('');
    if (cents == null || cents <= 0) return _queryFocus.requestFocus();
    final line = _basket.addOpenPrice(p, cents);
    if (times > 1) _basket.setQuantity(line.lineId, times);
    if (p.ageRestricted && mounted && !await _checkAge(p.name)) _basket.remove(line.lineId);
    _queryFocus.requestFocus();
  }

  /// Asks for 18+; the answer goes on the bill, a refusal is logged.
  Future<bool> _checkAge(String item) async {
    final svc = widget.services;
    final how = await confirmAge(context, item: item, today: svc.clock());
    if (how != null) {
      _basket.ageVerified = true;
      _basket.ageCheck = how;
      return true;
    }
    svc.sales
        .logRefusal(AgeRefusal(
            id: svc.newId(), registerId: svc.registerId, item: item, at: svc.clock(), staffName: widget.session?.staff.name))
        .then((_) => svc.sync?.nudge())
        .catchError((Object _) {});
    return false;
  }

  void _setQuantity(BasketLine line, int quantity) {
    if (quantity <= 0) {
      _basket.remove(line.lineId);
    } else {
      _basket.setQuantity(line.lineId, quantity);
    }
  }

  /// A price typed on the basket line. Below cost needs a second tap.
  Future<bool> _setPrice(BasketLine line, int cents) async {
    if (cents == line.unitPriceCents) return true;
    if (isBelowCost(priceCents: cents, costCents: line.costCents, gstFree: line.gstFree)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Sell below cost?'),
          content: Text('${formatCents(cents)} loses money on ${line.name}. '
              'Cost is ${formatCents(line.costCents)} ex GST.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              key: const Key('allow-below-cost'),
              style: FilledButton.styleFrom(backgroundColor: lossColor),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Sell below cost'),
            ),
          ],
        ),
      );
      if (ok != true) return false;
    }
    _basket.setUnitPrice(line.lineId, cents);
    return true;
  }

  /// A discount on the whole bill, in dollars or percent. Warns before it
  /// takes the bill below cost.
  Future<void> _billDiscount() async {
    if (_basket.isEmpty) return;
    final before = _basket.billDiscount;
    final picked = await askBillDiscount(context, current: before, totalCents: _basket.totalCents + _basket.billDiscountCents);
    if (picked == null || !mounted) return _queryFocus.requestFocus();
    _basket.setBillDiscount(picked.discount);
    if (picked.discount != null && _basket.profitCents < 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Sell below cost?'),
          content: Text('With this discount the bill loses ${formatCents(-_basket.profitCents)}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              key: const Key('allow-below-cost'),
              style: FilledButton.styleFrom(backgroundColor: lossColor),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Give the discount'),
            ),
          ],
        ),
      );
      if (ok != true) _basket.setBillDiscount(before);
    }
    _queryFocus.requestFocus();
  }

  /// Rounds the bill down for a bulk buy. Warns before it takes the bill
  /// below cost.
  Future<void> _roundOff() async {
    if (_basket.isEmpty) return;
    final before = _basket.roundOffCents;
    final cents = await askRoundOff(context,
        totalCents: _basket.totalCents + _basket.appliedRoundOffCents, currentCents: _basket.appliedRoundOffCents);
    if (cents == null || !mounted) return _queryFocus.requestFocus();
    _basket.setRoundOff(cents);
    if (cents > 0 && _basket.profitCents < 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Sell below cost?'),
          content: Text('Rounded off, the bill loses ${formatCents(-_basket.profitCents)}.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              key: const Key('allow-below-cost'),
              style: FilledButton.styleFrom(backgroundColor: lossColor),
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Round off anyway'),
            ),
          ],
        ),
      );
      if (ok != true) _basket.setRoundOff(before);
    }
    _queryFocus.requestFocus();
  }

  Future<void> _billNote() async {
    final text = await askBillNote(context, current: _basket.note);
    if (text != null) _basket.setNote(text);
    _queryFocus.requestFocus();
  }

  Future<void> _pay({Tender? quick}) async {
    if (_basket.isEmpty || _paying) return;
    if (_basket.needsAgeCheck) {
      final item = _basket.lines.firstWhere((l) => l.ageRestricted).name;
      if (!await _checkAge(item)) return;
    }
    if (!mounted) return;
    final svc = widget.services;
    // Shops can choose to open the drawer as soon as Pay is tapped.
    final openOnPay = await svc.settings.get(drawerOnPaySetting) == 'pay';
    // Paper only when the customer asks, unless the shop prints every receipt.
    final printAll = await svc.settings.get(printReceiptsSetting) == 'always';
    Future<bool> printIt(ReceiptDocument r) => svc.hardware.tryPrint(r);
    final cashOutMax = int.tryParse(await svc.settings.get(cashOutMaxSetting) ?? '') ?? defaultCashOutMax;

    if (openOnPay && !await svc.hardware.tryOpenDrawer() && mounted) tellCashier(drawerProblem, context: context);
    if (!mounted) return;
    _paying = true;
    final CompletedSale? sale;
    try {
      sale = await Navigator.of(context).push<CompletedSale>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => PaymentScreen(
            totalCents: _basket.totalCents,
            terminal: svc.hardware.terminal,
            newId: svc.newId,
            quick: quick,
            printed: printAll,
            onPrint: printIt,
            cashOutMaxCents: cashOutMax,
            giftCardBalance: svc.sync?.giftCardBalance,
            payLaterName: _basket.member?.name,
            owed: _basket.member == null || svc.sync == null ? null : () => svc.sync!.owedBy(_basket.member!.id),
            onProgress: _publishPaying,
            receiptUrl: _publishDone,
            onComplete: (plan) async {
              final s = svc.checkout.sale(_basket, plan,
                  number: await svc.sales.nextNumber(),
                  shiftId: widget.session?.shift.id,
                  staffId: widget.session?.staff.id,
                  staffName: widget.session?.staff.name);
              await svc.sales.save(s);
              svc.sync?.nudge();
              final receipt = svc.receipts.build(s);
              // A printer or drawer fault must never lose a saved sale.
              if (!openOnPay && s.payments.any((p) => p.inDrawer) && !await svc.hardware.tryOpenDrawer()) {
                tellCashier(drawerProblem);
              }
              final printed = printAll && await printIt(receipt);
              return (s, receipt, printed);
            },
          ),
        ),
      );
    } finally {
      // Pay must never stay dead after an error.
      _paying = false;
    }
    if (sale != null) {
      _loadQuickKeys();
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
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _activity(),
      child: _scaffold(context),
    );
  }

  Future<void> _openBills() async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => SalesHistoryScreen(services: widget.services, session: widget.session)));
    _queryFocus.requestFocus();
  }

  Future<void> _openProducts() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProductsScreen(services: widget.services)));
    _loadCategories();
    _loadDepartments();
    _search(_query.text);
    _queryFocus.requestFocus();
  }

  Future<void> _openStock() async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => StockScreen(services: widget.services, session: widget.session)));
    _loadCategories();
    _search(_query.text);
    _queryFocus.requestFocus();
  }

  Widget _phoneDrawer() {
    final t = Theme.of(context).textTheme;
    Widget item(String key, IconData icon, String label, Future<void> Function() open) => ListTile(
          key: Key(key),
          leading: Icon(icon),
          title: Text(label),
          onTap: () {
            Navigator.of(context).pop();
            open();
          },
        );
    return Drawer(
      child: SafeArea(
        child: ListView(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
            child: Text(widget.services.store.name, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
          ),
          if (widget.session != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Text('Signed in: ${widget.session!.staff.name}', style: t.bodyMedium),
            ),
          const Divider(),
          item('open-sales', Icons.receipt_long_outlined, 'Bills and returns', _openBills),
          item('open-products', Icons.inventory_2_outlined, 'Products', _openProducts),
          if (widget.services.stock != null) item('open-stock', Icons.warehouse_outlined, 'Stock', _openStock),
          const Divider(),
          SwitchListTile(
            key: const Key('show-profit'),
            secondary: const Icon(Icons.trending_up),
            title: const Text('Show cost and profit'),
            value: _showProfit,
            onChanged: (v) => setState(() => _showProfit = v),
          ),
        ]),
      ),
    );
  }

  Widget _scaffold(BuildContext context) {
    final phone = MediaQuery.sizeOf(context).width < 600;
    return Scaffold(
      appBar: AppBar(
        title: const Text('QuickPOS', key: Key('app-title'), style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.2)),
        actions: [
          if (widget.services.sync != null) SyncIndicator(services: widget.services, session: widget.session),
          if (!phone) ...[
            IconButton(
              key: const Key('open-sales'),
              tooltip: 'Bills and returns',
              icon: const Icon(Icons.receipt_long_outlined),
              onPressed: _openBills,
            ),
            IconButton(
              key: const Key('open-products'),
              tooltip: 'Products',
              icon: const Icon(Icons.inventory_2_outlined),
              onPressed: _openProducts,
            ),
            if (widget.services.stock != null)
              IconButton(
                key: const Key('open-stock'),
                tooltip: 'Stock',
                icon: const Icon(Icons.warehouse_outlined),
                onPressed: _openStock,
              ),
          ],
          MoreMenu(
              services: widget.services,
              session: widget.session,
              onSellGiftCard: widget.services.sync == null ? null : _sellGiftCard,
              onClosed: () {
                _loadDepartments();
                _search(_query.text);
                _queryFocus.requestFocus();
              }),
          if (widget.session != null) _staffMenu(widget.session!),
          if (!phone) ...[
            Row(children: [
              const Text('Show profit'),
              Switch(
                key: const Key('show-profit'),
                value: _showProfit,
                onChanged: (v) => setState(() => _showProfit = v),
              ),
            ]),
            const SizedBox(width: 8),
          ],
        ],
      ),
      // Phones: the screens that sit on the top bar on a till move here.
      drawer: phone ? _phoneDrawer() : null,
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
          categories: _categories,
          category: _category,
          onCategory: _pickCategory,
          quickKeys: _quickKeys,
          multiplier: _multiplier,
          departments: _departments,
          recent: _recent,
          onRecent: _useRecent,
          onCamera: cameraScanAvailable ? _cameraScan : null,
          soldOut: _soldOut,
          sideCategories: wide,
        );
        final basket = ListenableBuilder(
          listenable: _basket,
          builder: (_, _) => _BasketPane(
            basket: _basket,
            onPay: _pay,
            onQuick: (t) => _pay(quick: t),
            onMember: _member,
            onPark: _park,
            onRecall: _recall,
            parkedCount: _parkedCount,
            showProfit: _showProfit,
            onQuantity: _setQuantity,
            onPrice: _setPrice,
            onDiscount: _billDiscount,
            onRoundOff: _roundOff,
            onNote: _billNote,
          ),
        );
        if (phone) {
          return ListenableBuilder(
            listenable: _basket,
            builder: (_, _) => Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<int>(
                    key: const Key('phone-tabs'),
                    showSelectedIcon: false,
                    segments: [
                      const ButtonSegment(value: 0, icon: Icon(Icons.grid_view), label: Text('Products')),
                      ButtonSegment(
                        value: 1,
                        icon: const Icon(Icons.shopping_basket_outlined),
                        label: Text(_basket.isEmpty ? 'Basket' : 'Basket · ${_basket.itemCount}', key: const Key('phone-tab-basket')),
                      ),
                    ],
                    selected: {_phoneTab},
                    onSelectionChanged: (v) => setState(() => _phoneTab = v.first),
                  ),
                ),
              ),
              Expanded(
                child: IndexedStack(index: _phoneTab, children: [
                  catalogue,
                  _BasketPane(
                    basket: _basket,
                    phone: true,
                    onPay: _pay,
                    onQuick: (t) => _pay(quick: t),
                    onMember: _member,
                    onPark: _park,
                    onRecall: _recall,
                    parkedCount: _parkedCount,
                    showProfit: _showProfit,
                    onQuantity: _setQuantity,
                    onPrice: _setPrice,
                    onDiscount: _billDiscount,
                    onRoundOff: _roundOff,
                    onNote: _billNote,
                  ),
                ]),
              ),
              _PhonePayBar(
                basket: _basket,
                onPay: _pay,
                onQuick: (t) => _pay(quick: t),
                onShowBasket: () => setState(() => _phoneTab = 1),
              ),
            ]),
          );
        }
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
    required this.categories,
    required this.category,
    required this.onCategory,
    required this.quickKeys,
    required this.multiplier,
    this.departments = const [],
    this.recent = const [],
    this.onRecent,
    this.onCamera,
    this.soldOut = const {},
    this.sideCategories = false,
  });

  /// Products with nothing on hand: tagged Sold out (still sellable).
  final Set<String> soldOut;

  /// Wide screens list categories down the left of the products.
  final bool sideCategories;

  /// Department keys (price typed at the till), always on show.
  final List<Product> departments;

  /// Recent searches, under the history button in the search box.
  final List<String> recent;
  final ValueChanged<String>? onRecent;

  /// Scan with the camera; null where there is none.
  final VoidCallback? onCamera;

  final TextEditingController query;
  final FocusNode focus;
  final List<Product> results;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<Product> onTap;
  final bool showProfit;
  final List<String> categories;
  final String? category;
  final ValueChanged<String?> onCategory;
  final List<Product> quickKeys;
  final int? multiplier;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final soft = BorderRadius.circular(28);
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(children: [
        TextField(
          key: const Key('search-field'),
          controller: query,
          focusNode: focus,
          autofocus: true,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            prefixIcon: Icon(Icons.qr_code_scanner, color: scheme.onSurfaceVariant.withValues(alpha: 0.7)),
            suffixIcon: recent.isEmpty && onCamera == null
                ? null
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    if (recent.isNotEmpty)
                      PopupMenuButton<String>(
                        key: const Key('recent-searches'),
                        tooltip: 'Recent searches',
                        icon: const Icon(Icons.history),
                        onSelected: onRecent,
                        itemBuilder: (_) => [
                          for (final r in recent) PopupMenuItem(value: r, key: Key('recent-$r'), child: Text(r)),
                        ],
                      ),
                    if (onCamera != null)
                      IconButton(
                        key: const Key('camera-scan'),
                        tooltip: 'Scan with the camera',
                        icon: const Icon(Icons.photo_camera_outlined),
                        onPressed: onCamera,
                      ),
                    const SizedBox(width: 4),
                  ]),
            hintText: MediaQuery.sizeOf(context).width < 600 ? 'Scan or search' : 'Scan a barcode or type a product name',
            hintStyle: TextStyle(color: scheme.onSurfaceVariant.withValues(alpha: 0.55)),
            filled: true,
            fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            border: OutlineInputBorder(borderRadius: soft, borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(
                borderRadius: soft, borderSide: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5))),
            focusedBorder: OutlineInputBorder(
                borderRadius: soft, borderSide: BorderSide(color: scheme.primary.withValues(alpha: 0.6), width: 1.5)),
          ),
          onChanged: onChanged,
          onSubmitted: onSubmitted,
        ),
        if (multiplier != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Chip(
                key: const Key('multiplier'),
                avatar: const Icon(Icons.close, size: 16),
                label: Text('$multiplier × next item. Scan or tap it.'),
              ),
            ),
          ),
        if (departments.isNotEmpty) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 48,
            child: ListView(
              key: const Key('department-keys'),
              scrollDirection: Axis.horizontal,
              children: [
                for (final p in departments)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton(
                      key: Key('department-${p.id}'),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 16)),
                      onPressed: () => onTap(p),
                      child: Text('${p.name}  \$', style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (quickKeys.isNotEmpty && category == null && query.text.isEmpty) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 44,
            child: ListView(
              key: const Key('quick-keys'),
              scrollDirection: Axis.horizontal,
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Center(child: Icon(Icons.bolt, color: scheme.primary)),
                ),
                for (final p in quickKeys)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilledButton.tonal(
                      key: Key('quick-key-${p.id}'),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 14)),
                      onPressed: () => onTap(p),
                      child: Text('${p.name}  ${formatCents(p.priceCents)}',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (categories.isNotEmpty && !sideCategories) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 40,
            child: ListView(
              key: const Key('category-chips'),
              scrollDirection: Axis.horizontal,
              children: [
                for (final c in [null, ...categories])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      key: Key('category-${c ?? 'all'}'),
                      label: Text(c ?? 'All'),
                      selected: category == c,
                      showCheckmark: false,
                      shape: const StadiumBorder(),
                      onSelected: (_) => onCategory(c),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        Expanded(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (categories.isNotEmpty && sideCategories) ...[
              SizedBox(
                width: 168,
                child: ListView(
                  key: const Key('category-side'),
                  children: [
                    for (final c in [null, ...categories])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: ListTile(
                          key: Key('category-${c ?? 'all'}'),
                          dense: true,
                          selected: category == c,
                          selectedTileColor: scheme.primaryContainer,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          title: Text(c ?? 'All',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          onTap: () => onCategory(c),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(child: _grid(context)),
          ]),
        ),
      ]),
    );
  }

  Widget _grid(BuildContext context) => results.isEmpty
              ? const Center(child: Text('No matching products'))
              : GridView.builder(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 230,
                    mainAxisExtent: MediaQuery.sizeOf(context).width < 600 ? 100 : 124,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                  ),
                  itemCount: results.length,
                  itemBuilder: (_, i) => _ProductTile(
                    product: results[i],
                    showProfit: showProfit,
                    soldOut: soldOut.contains(results[i].id),
                    onTap: () => onTap(results[i]),
                  ),
                );
}

/// A product on the sale screen: name large and bold, cost and margin
/// bottom left, selling price bottom right.
class _ProductTile extends StatelessWidget {
  const _ProductTile(
      {required this.product, required this.showProfit, required this.onTap, this.soldOut = false});
  final Product product;
  final bool soldOut;
  final bool showProfit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final p = product;
    final m = marginBasisPoints(
        priceCents: p.priceCents, costCents: p.costCents, gstFree: p.gstFree);
    final tile = Material(
      color: soldOut ? scheme.surfaceContainerHighest : scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('product-${p.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(p.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700, height: 1.2)),
              const Spacer(),
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(
                  child: showProfit
                      ? Column(
                          key: Key('tile-cost-${p.id}'),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text('Cost ${formatCents(p.costCents)}', style: t.labelSmall),
                            ),
                            Text(formatBasisPoints(m),
                                maxLines: 1,
                                style: t.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w700, color: (m ?? 0) < 0 ? lossColor : profitColor)),
                          ],
                        )
                      : const SizedBox.shrink(),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 112),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(formatCents(p.priceCents) + (p.soldByWeight ? '/kg' : ''),
                        key: Key('tile-price-${p.id}'),
                        style: t.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: scheme.primary)),
                  ),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
    if (!soldOut) return tile;
    return Stack(children: [
      Positioned.fill(child: Opacity(opacity: 0.6, child: tile)),
      Positioned(
        top: 6,
        right: 6,
        child: IgnorePointer(
          child: DecoratedBox(
            key: Key('sold-out-${p.id}'),
            decoration: BoxDecoration(color: lossColor, borderRadius: BorderRadius.circular(6)),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text('Sold out', style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
      ),
    ]);
  }
}


class _BasketPane extends StatelessWidget {
  const _BasketPane(
      {required this.basket,
      required this.showProfit,
      required this.onQuantity,
      required this.onPrice,
      required this.onPay,
      required this.onQuick,
      required this.onMember,
      required this.onPark,
      required this.onRecall,
      required this.parkedCount,
      required this.onDiscount,
      required this.onNote,
      required this.onRoundOff,
      this.phone = false});

  /// Discount on the whole bill, and a note on it.
  final VoidCallback onDiscount;

  /// Round the total down, for a bulk buy.
  final VoidCallback onRoundOff;
  final VoidCallback onNote;
  final Basket basket;

  /// On a phone the total and pay buttons sit in a bar below both tabs.
  final bool phone;
  final VoidCallback onPay;
  final ValueChanged<Tender> onQuick;
  final VoidCallback onMember;
  final VoidCallback onPark;
  final VoidCallback onRecall;
  final int parkedCount;
  final bool showProfit;
  final void Function(BasketLine line, int quantity) onQuantity;
  final Future<bool> Function(BasketLine line, int cents) onPrice;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final lines = basket.lines;
    final member = basket.member;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
        child: Row(children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('basket-member'),
                onPressed: onMember,
                icon: Icon(member == null ? Icons.person_add_alt : Icons.card_membership),
                label: Text(member == null ? 'Add member' : member.name, overflow: TextOverflow.ellipsis),
              ),
            ),
          ),
          TextButton.icon(
            key: const Key('basket-park'),
            onPressed: basket.isEmpty ? null : onPark,
            icon: const Icon(Icons.pause_circle_outline),
            label: const Text('Park'),
          ),
          TextButton.icon(
            key: const Key('basket-recall'),
            onPressed: parkedCount == 0 ? null : onRecall,
            icon: Badge(
              isLabelVisible: parkedCount > 0,
              label: Text('$parkedCount'),
              child: const Icon(Icons.play_circle_outline),
            ),
            label: const Text('Recall'),
          ),
        ]),
      ),
      const Divider(height: 1),
      Expanded(
        child: lines.isEmpty
            ? const Center(child: Text('Basket is empty. Scan an item to start.'))
            : ListView.separated(
                itemCount: lines.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, i) => _LineTile(
                  key: ValueKey(lines[i].lineId),
                  line: lines[i],
                  showProfit: showProfit,
                  onQuantity: (q) => onQuantity(lines[i], q),
                  onPrice: (c) => onPrice(lines[i], c),
                ),
              ),
      ),
      const Divider(height: 1),
      Padding(
        padding: EdgeInsets.fromLTRB(16, phone ? 8 : 12, 16, phone ? 0 : 16),
        child: Column(children: [
          if (showProfit)
            _row(context, 'Cost ${formatCents(basket.costCents)}',
                'Profit ${formatCents(basket.profitCents)} · ${formatBasisPoints(basket.marginBp)}',
                color: (basket.marginBp ?? 0) < 0 ? lossColor : profitColor),
          _row(context, '${basket.itemCount} items',
              'GST incl. ${formatCents(basket.gstCents)}'),
          if (basket.savingCents > 0)
            _row(context, member == null ? 'Offers' : 'Member savings', 'Saving ${formatCents(basket.savingCents)}',
                color: profitColor),
          if (basket.discountOnlyCents > 0)
            _row(context, basket.billDiscount!.label, '−${formatCents(basket.discountOnlyCents)}',
                color: profitColor, key: const Key('bill-discount-row')),
          if (basket.note != null) _row(context, 'Note', basket.note!, key: const Key('bill-note-row')),
          Row(children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: TextButton.icon(
                  key: const Key('bill-discount'),
                  onPressed: basket.isEmpty ? null : onDiscount,
                  icon: const Icon(Icons.percent, size: 18),
                  label: Text(basket.billDiscount == null ? 'Discount' : 'Change discount'),
                ),
              ),
            ),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: TextButton.icon(
                  key: const Key('bill-note'),
                  onPressed: basket.isEmpty ? null : onNote,
                  icon: const Icon(Icons.sticky_note_2_outlined, size: 18),
                  label: Text(basket.note == null ? 'Note' : 'Change note'),
                ),
              ),
            ),
            if (phone) ...[
              const Spacer(),
              TextButton.icon(
                key: const Key('basket-clear'),
                onPressed: basket.isEmpty ? null : basket.clear,
                icon: const Icon(Icons.delete_sweep_outlined),
                label: const Text('Clear'),
              ),
            ],
          ]),
          // Bulk buys are often rounded down: the button sits right above
          // the total and the pay buttons.
          Row(children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: OutlinedButton.icon(
                  key: const Key('round-off'),
                  onPressed: basket.isEmpty ? null : onRoundOff,
                  icon: const Icon(Icons.price_change_outlined, size: 18),
                  label: Text(basket.appliedRoundOffCents > 0 ? 'Change round off' : 'Round off'),
                ),
              ),
            ),
            const Spacer(),
            if (basket.appliedRoundOffCents > 0)
              Text('Rounded off −${formatCents(basket.appliedRoundOffCents)}',
                  key: const Key('round-off-row'),
                  style: t.titleSmall?.copyWith(color: profitColor, fontWeight: FontWeight.w700)),
          ]),
          if (!phone) ...[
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
          // Most customers pay cash and need change, or split: the big
          // button opens the cash keypad. Card and exact cash are one tap.
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('pay'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 68)),
              onPressed: basket.isEmpty ? null : onPay,
              child: FittedBox(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('Pay ${formatCents(basket.totalCents)}',
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                  const Text('Cash & change · split · transfer', style: TextStyle(fontSize: 13)),
                ]),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              flex: 3,
              child: FilledButton.tonalIcon(
                key: const Key('quick-card'),
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: basket.isEmpty ? null : () => onQuick(Tender.card),
                icon: const Icon(Icons.credit_card, size: 20),
                label: FittedBox(child: Text('Card ${formatCents(basket.totalCents)}')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: OutlinedButton.icon(
                key: const Key('quick-cash'),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 48), foregroundColor: const Color(0xFF1F7A3A)),
                onPressed: basket.isEmpty ? null : () => onQuick(Tender.cash),
                icon: const Icon(Icons.payments_outlined, size: 20),
                label: FittedBox(child: Text('Exact ${formatCents(basket.cashTotalCents)}')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: TextButton(
                key: const Key('basket-clear'),
                onPressed: basket.isEmpty ? null : basket.clear,
                style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
                child: const Text('Clear'),
              ),
            ),
          ]),
          ],
        ]),
      ),
    ]);
  }

  Widget _row(BuildContext context, String left, String right, {Color? color, Key? key}) {
    final s = Theme.of(context).textTheme.bodyMedium;
    return Padding(
      key: key,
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

/// One basket line. Quantity and price are edited right on the line:
/// − and + under the name, and the unit price is a field you can type in.
class _LineTile extends StatefulWidget {
  const _LineTile(
      {super.key, required this.line, required this.showProfit, required this.onQuantity, required this.onPrice});
  final BasketLine line;
  final bool showProfit;
  final ValueChanged<int> onQuantity;
  final Future<bool> Function(int cents) onPrice;

  @override
  State<_LineTile> createState() => _LineTileState();
}

class _LineTileState extends State<_LineTile> {
  bool _editing = false;

  /// Tap the price (each or the line total) to change it.
  Future<void> _editPrice() async {
    if (_editing || widget.line.locked) return;
    _editing = true;
    try {
      final cents = await showDialog<int>(context: context, builder: (_) => _PriceDialog(line: widget.line));
      if (cents != null && mounted) await widget.onPrice(cents);
    } finally {
      _editing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final l = widget.line;
    final m = l.marginBp;
    final id = l.productId;
    final profitStyle = t.bodySmall?.copyWith(
        color: l.belowCost ? lossColor : profitColor,
        fontWeight: FontWeight.w600);
    Widget round(IconData icon, Key key, VoidCallback onTap) => SizedBox(
          width: 36,
          height: 36,
          child: IconButton.filledTonal(
            key: key,
            padding: EdgeInsets.zero,
            iconSize: 18,
            onPressed: onTap,
            icon: Icon(icon),
          ),
        );
    return Padding(
      key: Key('line-$id'),
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text('${l.name}${l.ageRestricted ? '  18+' : ''}',
                style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 8),
          InkWell(
            key: Key('line-total-$id'),
            borderRadius: BorderRadius.circular(6),
            onTap: l.locked || l.isWeighed ? null : _editPrice,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Text(formatCents(l.totalCents),
                  style: t.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      decoration: l.locked || l.isWeighed ? null : TextDecoration.underline,
                      decorationStyle: TextDecorationStyle.dotted)),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          if (l.isWeighed)
            Text('${formatKg(l.weightGrams!)} @ ${formatCents(l.perKgCents ?? 0)}/kg', style: t.bodyMedium)
          else ...[
            round(l.quantity > 1 ? Icons.remove : Icons.delete_outline, Key('qty-minus-$id'),
                () => widget.onQuantity(l.quantity - 1)),
            SizedBox(
              width: 40,
              child: Text('${l.quantity}',
                  key: Key('qty-$id'), textAlign: TextAlign.center, style: t.titleMedium),
            ),
            round(Icons.add, Key('qty-plus-$id'), () => widget.onQuantity(l.quantity + 1)),
            const SizedBox(width: 8),
            Text('×', style: t.bodyMedium),
            Flexible(
              child: TextButton(
                key: Key('price-$id'),
                onPressed: l.locked ? null : _editPrice,
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: const Size(0, 36)),
                child: FittedBox(
                    fit: BoxFit.scaleDown, child: Text('${formatCents(l.unitPriceCents)} each', style: t.bodyLarge)),
              ),
            ),
          ],
          const Spacer(),
          IconButton(
            key: Key('remove-$id'),
            tooltip: 'Remove',
            icon: const Icon(Icons.close),
            onPressed: () => widget.onQuantity(0),
          ),
        ]),
        if (l.unitPriceCents != l.shelfPriceCents)
          Text('Shelf price ${formatCents(l.shelfPriceCents)}', style: t.bodySmall),
        if (l.priceNote != null && !l.priceOverridden)
          Text(l.priceNote!, key: Key('note-$id'), style: t.bodySmall?.copyWith(color: profitColor)),
        if (l.dealNote != null)
          Text('${l.dealNote}  -${formatCents(l.dealDiscountCents)}',
              key: Key('deal-$id'), style: t.bodySmall?.copyWith(color: profitColor)),
        if (widget.showProfit)
          Text(
            'Cost ${formatCents(l.costCents)} · Sell ${formatCents(l.unitPriceCents)} · '
            'Profit ${formatBasisPoints(m)}${l.belowCost ? ' · BELOW COST' : ''}',
            style: profitStyle,
          ),
      ]),
    );
  }
}


/// Change a line's price: type the price each, or the total for the line
/// (worked back to a price each). Returns the new price each in cents.
class _PriceDialog extends StatefulWidget {
  const _PriceDialog({required this.line});
  final BasketLine line;

  @override
  State<_PriceDialog> createState() => _PriceDialogState();
}

class _PriceDialogState extends State<_PriceDialog> {
  late final _c = TextEditingController(text: (widget.line.unitPriceCents / 100).toStringAsFixed(2));
  bool _total = false;

  @override
  void initState() {
    super.initState();
    _c.selection = TextSelection(baseOffset: 0, extentOffset: _c.text.length);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  int get _qty => widget.line.quantity;

  int? get _each {
    final v = parseDollars(_c.text);
    if (v == null || v < 0) return null;
    return _total ? roundDiv(v, _qty) : v;
  }

  @override
  Widget build(BuildContext context) {
    final each = _each;
    return AlertDialog(
      title: Text(widget.line.name),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_qty > 1)
            SegmentedButton<bool>(
              segments: [
                const ButtonSegment(value: false, label: Text('Price each', key: Key('price-mode-each'))),
                ButtonSegment(value: true, label: Text('Total for $_qty', key: const Key('price-mode-total'))),
              ],
              selected: {_total},
              onSelectionChanged: (v) => setState(() {
                _total = v.first;
                final e = each ?? widget.line.unitPriceCents;
                _c.text = ((_total ? e * _qty : e) / 100).toStringAsFixed(2);
              }),
            ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('price-edit'),
            controller: _c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(prefixText: '\$ ', labelText: _total ? 'Total for $_qty' : 'Price each'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              final e = _each;
              if (e != null) Navigator.pop(context, e);
            },
          ),
          const SizedBox(height: 8),
          if (each != null && _qty > 1) Text('$_qty × ${formatCents(each)} = ${formatCents(each * _qty)}'),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const Key('price-ok'),
          onPressed: each == null ? null : () => Navigator.pop(context, each),
          child: const Text('Change price'),
        ),
      ],
    );
  }
}

/// Phone only: the total and the pay buttons, always in reach under both tabs.
class _PhonePayBar extends StatelessWidget {
  const _PhonePayBar({required this.basket, required this.onPay, required this.onQuick, required this.onShowBasket});
  final Basket basket;
  final VoidCallback onPay;
  final ValueChanged<Tender> onQuick;
  final VoidCallback onShowBasket;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final empty = basket.isEmpty;
    return Material(
      color: scheme.surfaceContainerLow,
      elevation: 6,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: empty ? null : onShowBasket,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(empty ? 'No items yet' : '${basket.itemCount} ${basket.itemCount == 1 ? 'item' : 'items'}',
                        style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(formatCents(basket.totalCents),
                          key: const Key('basket-total'), style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                    ),
                  ]),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 150,
                child: FilledButton(
                  key: const Key('pay'),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 56)),
                  onPressed: empty ? null : onPay,
                  child: const Text('Pay', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  key: const Key('quick-card'),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                  onPressed: empty ? null : () => onQuick(Tender.card),
                  icon: const Icon(Icons.credit_card, size: 18),
                  label: const Text('Card'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('quick-cash'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44), foregroundColor: const Color(0xFF1F7A3A)),
                  onPressed: empty ? null : () => onQuick(Tender.cash),
                  icon: const Icon(Icons.payments_outlined, size: 18),
                  label: FittedBox(child: Text('Exact ${formatCents(basket.cashTotalCents)}')),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
