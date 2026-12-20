import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../data/member_repository.dart';
import '../data/parked_sale_repository.dart';
import '../domain/basket.dart' show BillDiscount;
import '../domain/gift_card.dart';
import '../domain/member.dart';
import '../domain/product.dart';
import '../domain/sale.dart' show AgeCheck;
import '../domain/scale_barcode.dart';
import '../hardware/hardware.dart';

/// What the member dialog decided.
sealed class MemberChoice {}

class PickMember extends MemberChoice {
  PickMember(this.member);
  final Member member;
}

class RemoveMember extends MemberChoice {}

/// Find a member by phone, card or name, or sign a new one up.
class MemberDialog extends StatefulWidget {
  const MemberDialog({super.key, required this.repo, required this.newId, this.current});
  final MemberRepository repo;
  final String Function() newId;
  final Member? current;

  @override
  State<MemberDialog> createState() => _MemberDialogState();
}

class _MemberDialogState extends State<MemberDialog> {
  final _query = TextEditingController();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _card = TextEditingController();
  final _discount = TextEditingController();
  List<Member> _results = const [];
  bool _adding = false;
  bool _more = false;
  String? _error;
  bool _saving = false;
  int _seq = 0;

  @override
  void dispose() {
    for (final c in [_query, _name, _phone, _email, _card, _discount]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _search('');
  }

  /// Every keystroke: a full mobile number (10 digits) that belongs to a
  /// member picks them straight away; anything else filters the list.
  Future<void> _search(String q) async {
    final seq = ++_seq;
    if (Member.digits(q).length >= 10 && Member.digits(q).length == q.replaceAll(RegExp(r'[\s()+-]'), '').length) {
      final m = await widget.repo.byCode(q);
      if (!mounted || seq != _seq) return;
      if (m != null) return Navigator.pop(context, PickMember(m));
    }
    final r = await widget.repo.search(q, limit: 200);
    if (mounted && seq == _seq) setState(() => _results = r);
  }

  /// Removes a member from the tills (kept in sales history). Asks first.
  Future<void> _remove(Member m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove ${m.name}?'),
        content: const Text('They stop getting member prices. Their past bills are kept.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(key: const Key('member-remove-ok'), onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await widget.repo.save(Member(
        id: m.id,
        name: m.name,
        phone: m.phone,
        email: m.email,
        cardCode: m.cardCode,
        discountBp: m.discountBp,
        active: false,
      ));
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not remove: $e');
      return;
    }
    // The bill loses the member if it was the one removed.
    if (widget.current?.id == m.id && mounted) return Navigator.pop(context, RemoveMember());
    await _search(_query.text);
  }

  /// Enter (or a card scanner): an exact card or phone, else the only match.
  Future<void> _submit(String q) async {
    final m = await widget.repo.byCode(q);
    if (!mounted) return;
    if (m != null) {
      Navigator.pop(context, PickMember(m));
    } else {
      await _search(q);
      if (mounted && _results.length == 1 && q.trim().isNotEmpty) Navigator.pop(context, PickMember(_results.first));
    }
  }

  bool get _queryIsPhone {
    final q = _query.text.trim();
    final d = Member.digits(q);
    return d.length >= 8 && d.length == q.replaceAll(RegExp(r'[\s()+-]'), '').length;
  }

  void _startAdding() {
    final q = _query.text.trim();
    setState(() {
      _adding = true;
      _error = null;
      if (_queryIsPhone) {
        _phone.text = q;
      } else if (q.isNotEmpty && Member.digits(q).isEmpty) {
        _name.text = q;
      }
    });
  }

  /// One save at a time: a double tap must not sign up the same person twice.
  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _checkAndSave();
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not save the member on this till ($e). Try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _checkAndSave() async {
    final name = _name.text.trim();
    final phone = _phone.text.trim();
    if (phone.isEmpty && name.isEmpty) return setState(() => _error = 'Enter their mobile and name');
    if (name.isEmpty) return setState(() => _error = 'Enter a name');
    if (phone.isNotEmpty && Member.digits(phone).length < 8) return setState(() => _error = 'Mobile number looks short');
    if (phone.isNotEmpty && await widget.repo.byCode(phone) != null) {
      return setState(() => _error = 'A member already has this phone number');
    }
    final email = _email.text.trim();
    if (email.isNotEmpty && !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      return setState(() => _error = 'That email looks wrong');
    }
    if (email.isNotEmpty && await widget.repo.byEmail(email) != null) {
      return setState(() => _error = 'A member already has this email');
    }
    final card = _card.text.trim();
    if (card.isNotEmpty && await widget.repo.byCode(card) != null) {
      return setState(() => _error = 'This card is already used');
    }
    final pct = _discount.text.trim().replaceAll('%', '');
    final discount = pct.isEmpty ? 0 : ((double.tryParse(pct) ?? -1) * 100).round();
    if (discount < 0 || discount > 5000) return setState(() => _error = 'Discount is a percent from 0 to 50');
    final m = Member(
      id: widget.newId(),
      name: name,
      phone: phone.isEmpty ? null : phone,
      email: email.isEmpty ? null : email,
      cardCode: card.isEmpty ? null : card,
      discountBp: discount,
    );
    await widget.repo.save(m);
    if (mounted) Navigator.pop(context, PickMember(m));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_adding ? 'New member' : 'Member for this bill'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(child: _adding ? _form() : _finder()),
      ),
      actions: _adding
          ? [
              TextButton(onPressed: () => setState(() => _adding = false), child: const Text('Back')),
              FilledButton.icon(
                  key: const Key('member-save'),
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.check),
                  label: const Text('Save and add to bill')),
            ]
          : [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }

  Widget _avatar(Member m) => CircleAvatar(child: Text(m.name.isEmpty ? '?' : m.name.characters.first.toUpperCase()));

  Widget _finder() {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final q = _query.text.trim();
    final current = widget.current;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (current != null) ...[
        Card(
          key: const Key('member-current'),
          margin: EdgeInsets.zero,
          color: cs.secondaryContainer,
          child: ListTile(
            leading: _avatar(current),
            title: Text(current.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            subtitle: Text(['On this bill', if (current.phone != null) current.phone!].join(' · ')),
            trailing: TextButton.icon(
                key: const Key('member-remove'),
                onPressed: () => Navigator.pop(context, RemoveMember()),
                icon: const Icon(Icons.close),
                label: const Text('Remove')),
          ),
        ),
        const SizedBox(height: 12),
      ],
      Row(children: [
        Expanded(
          child: TextField(
            key: const Key('member-search'),
            controller: _query,
            autofocus: true,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: 'Mobile, last 4 digits, card or name',
              suffixIcon: q.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _query.clear();
                        _search('');
                        setState(() {});
                      }),
            ),
            onChanged: (v) {
              setState(() {});
              _search(v);
            },
            onSubmitted: _submit,
          ),
        ),
        const SizedBox(width: 8),
        FilledButton.tonalIcon(
            key: const Key('member-new'),
            onPressed: _startAdding,
            icon: const Icon(Icons.person_add_alt),
            label: const Text('New')),
      ]),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
        child: Text('Tip: scan their member card, or type their mobile on the sale screen and press Enter.',
            style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
      ),
      if (_results.isEmpty)
        q.isEmpty
            ? const Padding(padding: EdgeInsets.all(16), child: Text('No members yet. Tap New to sign one up.'))
            : Card(
                key: const Key('member-none'),
                margin: EdgeInsets.zero,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('No member found for "$q"', style: t.titleSmall),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      key: const Key('member-signup'),
                      onPressed: _startAdding,
                      icon: const Icon(Icons.person_add_alt),
                      label: Text(_queryIsPhone ? 'Sign up $q as a new member' : 'Sign up a new member'),
                    ),
                  ]),
                ),
              )
      else ...[
        if (q.isEmpty)
          Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Text('All members (${_results.length})', style: t.labelLarge?.copyWith(color: cs.onSurfaceVariant))),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 340),
          child: ListView.separated(
            key: const Key('member-list'),
            shrinkWrap: true,
            itemCount: _results.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, i) {
              final m = _results[i];
              return ListTile(
                key: Key('member-${m.id}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: _avatar(m),
                title: Text(m.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                subtitle: Text([m.phone, m.cardCode].whereType<String>().join(' · ')),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (m.discountBp > 0)
                    Chip(
                        key: Key('member-discount-${m.id}'),
                        label: Text('${m.discountText} off'),
                        visualDensity: VisualDensity.compact),
                  IconButton(
                    key: Key('member-remove-${m.id}'),
                    tooltip: 'Remove member',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _remove(m),
                  ),
                ]),
                selected: current?.id == m.id,
                onTap: () => Navigator.pop(context, PickMember(m)),
              );
            },
          ),
        ),
      ],
    ]);
  }

  Widget _form() => Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
            key: const Key('member-phone'),
            controller: _phone,
            autofocus: _phone.text.isEmpty,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Mobile', prefixIcon: Icon(Icons.phone_iphone))),
        const SizedBox(height: 8),
        TextField(
            key: const Key('member-name'),
            controller: _name,
            autofocus: _phone.text.isNotEmpty,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            decoration: const InputDecoration(labelText: 'Name', prefixIcon: Icon(Icons.person_outline))),
        if (!_more)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                key: const Key('member-more'),
                onPressed: () => setState(() => _more = true),
                icon: const Icon(Icons.add),
                label: const Text('Email, member card or discount')),
          )
        else ...[
          const SizedBox(height: 8),
          TextField(
              key: const Key('member-email'),
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'Email (optional)')),
          const SizedBox(height: 8),
          TextField(
              key: const Key('member-card'),
              controller: _card,
              decoration: const InputDecoration(labelText: 'Member card number (optional)')),
          const SizedBox(height: 8),
          TextField(
              key: const Key('member-discount'),
              controller: _discount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                  labelText: 'Member discount % (optional)',
                  suffixText: '%',
                  helperText: 'Off the shelf price on every item. Never below cost.')),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
      ]);
}

/// Asks for a note to find the parked sale again. Null when cancelled.
Future<String?> askParkLabel(BuildContext context) =>
    showDialog<String>(context: context, builder: (_) => const _ParkLabelDialog());

class _ParkLabelDialog extends StatefulWidget {
  const _ParkLabelDialog();
  @override
  State<_ParkLabelDialog> createState() => _ParkLabelDialogState();
}

class _ParkLabelDialogState extends State<_ParkLabelDialog> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Park this sale'),
        content: TextField(
          key: const Key('park-label'),
          controller: _c,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Note (optional)', hintText: 'e.g. Lady in blue, getting wallet'),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
              key: const Key('park-confirm'), onPressed: () => Navigator.pop(context, _c.text.trim()), child: const Text('Park')),
        ],
      );
}

/// Asks for the weight of a loose item sold per kg. Grams, or null when cancelled.
Future<int?> askWeight(BuildContext context, Product p) =>
    showDialog<int>(context: context, builder: (_) => _WeightDialog(p));

class _WeightDialog extends StatefulWidget {
  const _WeightDialog(this.product);
  final Product product;
  @override
  State<_WeightDialog> createState() => _WeightDialogState();
}

class _WeightDialogState extends State<_WeightDialog> {
  final _c = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _ok() {
    final g = parseKg(_c.text);
    if (g == null) {
      setState(() => _error = 'Enter the weight in kg, like 0.452');
      return;
    }
    Navigator.pop(context, g);
  }

  @override
  Widget build(BuildContext context) {
    final g = parseKg(_c.text);
    return AlertDialog(
      title: Text(widget.product.name),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${formatCents(widget.product.priceCents)} per kg'),
        const SizedBox(height: 12),
        TextField(
          key: const Key('weight-kg'),
          controller: _c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Weight (kg)', hintText: '0.452', errorText: _error, suffixText: 'kg'),
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _ok(),
        ),
        const SizedBox(height: 8),
        Text(g == null ? ' ' : formatCents((widget.product.priceCents * g + 500) ~/ 1000),
            key: const Key('weight-price'), style: Theme.of(context).textTheme.titleLarge),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('weight-ok'), onPressed: _ok, child: const Text('Add')),
      ],
    );
  }
}

/// Lists parked sales; returns the id of the one to bring back.
Future<String?> pickParkedSale(BuildContext context, List<ParkedSale> sales) => showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Parked sales'),
        content: SizedBox(
          width: 420,
          child: sales.isEmpty
              ? const Text('No parked sales on this till')
              : ListView(shrinkWrap: true, children: [
                  for (final s in sales)
                    ListTile(
                      key: Key('parked-${s.id}'),
                      leading: const Icon(Icons.pause_circle_outline),
                      title: Text(s.label?.isNotEmpty == true ? s.label! : '${s.itemCount} items'),
                      subtitle: Text([
                        _time(s.createdAt),
                        if (s.staffName != null) s.staffName!,
                        if (s.member != null) s.member!.name,
                        '${s.itemCount} items',
                      ].join(' · ')),
                      trailing: Text(formatCents(s.totalCents)),
                      onTap: () => Navigator.pop(ctx, s.id),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );

String _time(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
}

/// Born on or before this date means 18 or over today.
DateTime adultBornBy(DateTime today) {
  final t = today.toLocal();
  // 29 February birthdays turn 18 on 1 March in non-leap years.
  final d = DateTime(t.year - 18, t.month, t.day);
  return d.month != t.month ? DateTime(t.year - 18, t.month + 1, 0) : d;
}

/// Asks the cashier to check ID. True: customer is 18+. False: refused.
Future<AgeCheck?> confirmAge(BuildContext context, {required String item, required DateTime today}) async {
  final by = adultBornBy(today);
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return showDialog<AgeCheck>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.badge_outlined, size: 40),
      title: const Text('Check ID: 18+ only'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('$item can only be sold to adults.'),
        const SizedBox(height: 12),
        Text('Born on or before', style: Theme.of(ctx).textTheme.bodyMedium),
        Text('${by.day} ${months[by.month - 1]} ${by.year}',
            key: const Key('age-born-by'), style: Theme.of(ctx).textTheme.headlineSmall),
        const SizedBox(height: 8),
        const Text('Ask anyone who looks under 25 for photo ID. Digital licences count. '
            'Your answer is kept with the bill, and a refusal is logged.'),
      ]),
      actions: [
        TextButton(key: const Key('age-refuse'), onPressed: () => Navigator.pop(ctx), child: const Text('Refuse, remove item')),
        OutlinedButton(
            key: const Key('age-over25'),
            onPressed: () => Navigator.pop(ctx, AgeCheck.over25),
            child: const Text('Clearly over 25')),
        FilledButton(
            key: const Key('age-ok'), onPressed: () => Navigator.pop(ctx, AgeCheck.id), child: const Text('ID checked, 18+')),
      ],
    ),
  );
}

/// A department key: the cashier types the price. Null when cancelled.
Future<int?> askOpenPrice(BuildContext context, Product p) async {
  final c = TextEditingController();
  final cents = await showDialog<int>(
    context: context,
    builder: (ctx) {
      void done() {
        final v = parseDollars(c.text);
        if (v != null && v > 0) Navigator.pop(ctx, v);
      }

      return AlertDialog(
        title: Text(p.name),
        content: TextField(
          key: const Key('open-price'),
          controller: c,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Price', prefixText: '\$ ', helperText: p.gstFree ? 'GST-free' : 'Includes GST'),
          onSubmitted: (_) => done(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(key: const Key('open-price-ok'), onPressed: done, child: const Text('Add')),
        ],
      );
    },
  );
  c.dispose();
  return cents;
}

/// Selling a gift card: its code (scan the card, or make a new one) and
/// the amount to put on it. Null when cancelled.
Future<({String code, int amountCents})?> askGiftCardSale(BuildContext context) =>
    showDialog<({String code, int amountCents})>(context: context, builder: (_) => const _GiftCardSaleDialog());

class _GiftCardSaleDialog extends StatefulWidget {
  const _GiftCardSaleDialog();
  @override
  State<_GiftCardSaleDialog> createState() => _GiftCardSaleDialogState();
}

class _GiftCardSaleDialogState extends State<_GiftCardSaleDialog> {
  final _code = TextEditingController();
  final _amount = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    _amount.dispose();
    super.dispose();
  }

  void _done() {
    final code = cleanGiftCardCode(_code.text);
    final cents = parseDollars(_amount.text);
    if (code == null) return setState(() => _error = 'Scan the card, type its code, or tap New code.');
    if (cents == null || cents < 500 || cents > 100000) {
      return setState(() => _error = 'Amount from \$5 to \$1,000.');
    }
    Navigator.pop(context, (code: code, amountCents: cents));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Sell gift card'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              key: const Key('giftcard-sell-code'),
              controller: _code,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Card code',
                helperText: 'Scan a printed card, or make a code and write it on the card',
                suffixIcon: TextButton(
                  key: const Key('giftcard-new-code'),
                  onPressed: () => setState(() => _code.text = newGiftCardCode()),
                  child: const Text('New code'),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              for (final d in const [25, 50, 100])
                ActionChip(
                    key: Key('giftcard-amount-$d'),
                    label: Text('\$$d'),
                    onPressed: () => setState(() => _amount.text = '$d.00')),
            ]),
            TextField(
              key: const Key('giftcard-sell-amount'),
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Amount', prefixText: '\$ '),
              onSubmitted: (_) => _done(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, key: const Key('giftcard-sell-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 8),
            const Text('The money goes on the card once the bill is paid. A card that already has money is topped up.'),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const Key('giftcard-sell-ok'), onPressed: _done, child: const Text('Add to bill')),
        ],
      );
}

/// A receipt on screen: the logo, then the text as the printer lays it out.
class ReceiptView extends StatelessWidget {
  const ReceiptView(this.receipt, {super.key, this.textKey});
  final ReceiptDocument receipt;
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    final text = Text(receipt.lines.join('\n'),
        key: textKey,
        style: const TextStyle(
            fontFamily: 'monospace', fontFamilyFallback: ['Courier New', 'Courier'], fontSize: 13, height: 1.3));
    if (receipt.logoPng == null) return text;
    return Column(crossAxisAlignment: CrossAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
      Image.memory(Uint8List.fromList(receipt.logoPng!), height: 64, errorBuilder: (_, _, _) => const SizedBox()),
      const SizedBox(height: 4),
      text,
    ]);
  }
}

/// Why the drawer is being opened with no sale. Null when cancelled.
Future<String?> askDrawerReason(BuildContext context) =>
    showDialog<String>(context: context, builder: (_) => const _DrawerReasonDialog());

class _DrawerReasonDialog extends StatefulWidget {
  const _DrawerReasonDialog();

  @override
  State<_DrawerReasonDialog> createState() => _DrawerReasonDialogState();
}

class _DrawerReasonDialogState extends State<_DrawerReasonDialog> {
  static const reasons = ['Change for the till', 'Swap notes or coins for a customer', 'Fix wrong change', 'Cash taken to the safe'];
  final _other = TextEditingController();

  @override
  void dispose() {
    _other.dispose();
    super.dispose();
  }

  void _done() {
    final t = _other.text.trim();
    Navigator.pop(context, t.isEmpty ? null : t);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Why open the drawer?'),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('This is kept with your name and shows on the owner site.'),
              const SizedBox(height: 8),
              for (final (i, r) in reasons.indexed)
                ListTile(key: Key('drawer-reason-$i'), title: Text(r), onTap: () => Navigator.pop(context, r)),
              TextField(
                key: const Key('drawer-reason-other'),
                controller: _other,
                decoration: const InputDecoration(labelText: 'Something else'),
                onSubmitted: (_) => _done(),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const Key('drawer-open-ok'), onPressed: _done, child: const Text('Open drawer')),
        ],
      );
}

/// What the bill discount dialog decided: a discount, or none (removed).
class BillDiscountChoice {
  const BillDiscountChoice(this.discount);
  final BillDiscount? discount;
}

/// Asks for a discount on the whole bill: dollars off or a percentage.
/// Null when cancelled.
Future<BillDiscountChoice?> askBillDiscount(BuildContext context, {BillDiscount? current, required int totalCents}) =>
    showDialog<BillDiscountChoice>(
        context: context, builder: (_) => _BillDiscountDialog(current: current, totalCents: totalCents));

class _BillDiscountDialog extends StatefulWidget {
  const _BillDiscountDialog({this.current, required this.totalCents});
  final BillDiscount? current;
  final int totalCents;

  @override
  State<_BillDiscountDialog> createState() => _BillDiscountDialogState();
}

class _BillDiscountDialogState extends State<_BillDiscountDialog> {
  late bool _percent = widget.current?.amountCents == null;
  late final _c = TextEditingController(
      text: widget.current == null
          ? ''
          : widget.current!.percentBp != null
              ? (widget.current!.percentBp! / 100).toStringAsFixed(widget.current!.percentBp! % 100 == 0 ? 0 : 1)
              : (widget.current!.amountCents! / 100).toStringAsFixed(2));
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  BillDiscount? _parse() {
    final text = _c.text.trim();
    if (_percent) {
      final v = double.tryParse(text);
      if (v == null || v <= 0 || v > 100) return null;
      return BillDiscount.percent((v * 100).round());
    }
    final cents = parseDollars(text);
    if (cents == null || cents <= 0 || cents > widget.totalCents) return null;
    return BillDiscount.amount(cents);
  }

  void _ok() {
    final d = _parse();
    if (d == null) {
      setState(() => _error = _percent ? 'Type a percentage from 1 to 100' : 'Type an amount up to ${formatCents(widget.totalCents)}');
      return;
    }
    Navigator.pop(context, BillDiscountChoice(d));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Discount on the whole bill'),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('% off', key: Key('discount-percent'))),
                ButtonSegment(value: false, label: Text('\$ off', key: Key('discount-dollars'))),
              ],
              selected: {_percent},
              onSelectionChanged: (v) => setState(() {
                _percent = v.first;
                _error = null;
              }),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('discount-value'),
              controller: _c,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                prefixText: _percent ? null : '\$ ',
                suffixText: _percent ? '%' : null,
                errorText: _error,
                helperText: 'Spread over the items, so GST stays right. Gift cards are left out.',
              ),
              onSubmitted: (_) => _ok(),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              for (final p in [5, 10, 15, 20])
                ActionChip(
                  key: Key('discount-quick-$p'),
                  label: Text('$p%'),
                  onPressed: () => Navigator.pop(context, BillDiscountChoice(BillDiscount.percent(p * 100))),
                ),
            ]),
          ]),
        ),
        actions: [
          if (widget.current != null)
            TextButton(
              key: const Key('discount-remove'),
              onPressed: () => Navigator.pop(context, const BillDiscountChoice(null)),
              child: const Text('Remove discount'),
            ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const Key('discount-ok'), onPressed: _ok, child: const Text('Apply')),
        ],
      );
}

/// A note on the whole bill, printed on the receipt. Null when cancelled;
/// empty text removes the note.
Future<String?> askBillNote(BuildContext context, {String? current}) =>
    showDialog<String>(context: context, builder: (_) => _BillNoteDialog(current: current));

class _BillNoteDialog extends StatefulWidget {
  const _BillNoteDialog({this.current});
  final String? current;

  @override
  State<_BillNoteDialog> createState() => _BillNoteDialogState();
}

class _BillNoteDialogState extends State<_BillNoteDialog> {
  late final _c = TextEditingController(text: widget.current ?? '');

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Note on this bill'),
        content: SizedBox(
          width: 400,
          child: TextField(
            key: const Key('note-text'),
            controller: _c,
            autofocus: true,
            maxLength: 500,
            maxLines: 3,
            decoration: const InputDecoration(hintText: 'Printed on the receipt, e.g. "Deliver Friday"'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const Key('note-ok'), onPressed: () => Navigator.pop(context, _c.text), child: const Text('Save note')),
        ],
      );
}

/// Asks what to round the bill down to, for a bulk buy: a quick button
/// for the nearest $1, $5 or $10 below, or a typed total. [totalCents] is
/// the bill before any round off. Returns the cents to take off (0 removes
/// the round off), or null when cancelled.
Future<int?> askRoundOff(BuildContext context, {required int totalCents, int currentCents = 0}) =>
    showDialog<int>(
        context: context, builder: (_) => _RoundOffDialog(totalCents: totalCents, currentCents: currentCents));

class _RoundOffDialog extends StatefulWidget {
  const _RoundOffDialog({required this.totalCents, required this.currentCents});
  final int totalCents;
  final int currentCents;

  @override
  State<_RoundOffDialog> createState() => _RoundOffDialogState();
}

class _RoundOffDialogState extends State<_RoundOffDialog> {
  late final _c = TextEditingController(
      text: widget.currentCents > 0 ? ((widget.totalCents - widget.currentCents) / 100).toStringAsFixed(2) : '');
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _ok() {
    final cents = parseDollars(_c.text.trim());
    if (cents == null || cents < 0 || cents >= widget.totalCents) {
      setState(() => _error = 'Type a total below ${formatCents(widget.totalCents)}');
      return;
    }
    Navigator.pop(context, widget.totalCents - cents);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.totalCents;
    final steps = <int>{
      for (final step in [100, 500, 1000, 5000])
        if (total > step && total % step != 0) total - total % step,
    }.toList()
      ..sort((a, b) => b.compareTo(a));
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Round off the bill'),
      content: SizedBox(
        width: 400,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Bill ${formatCents(total)}', style: t.titleMedium),
          const SizedBox(height: 12),
          if (steps.isNotEmpty)
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final to in steps.take(3))
                ActionChip(
                  key: Key('round-to-$to'),
                  label: Text('${formatCents(to)}  (−${formatCents(total - to)})'),
                  onPressed: () => Navigator.pop(context, total - to),
                ),
            ]),
          const SizedBox(height: 12),
          TextField(
            key: const Key('round-off-total'),
            controller: _c,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'New total',
              prefixText: '\$ ',
              errorText: _error,
              helperText: 'Taken off the items like a discount, so GST stays right.',
            ),
            onSubmitted: (_) => _ok(),
          ),
        ]),
      ),
      actions: [
        if (widget.currentCents > 0)
          TextButton(
            key: const Key('round-off-remove'),
            onPressed: () => Navigator.pop(context, 0),
            child: const Text('Remove round off'),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('round-off-ok'), onPressed: _ok, child: const Text('Round off')),
      ],
    );
  }
}
