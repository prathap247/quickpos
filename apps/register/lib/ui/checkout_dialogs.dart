import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../data/member_repository.dart';
import '../data/parked_sale_repository.dart';
import '../domain/member.dart';
import '../domain/product.dart';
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
  String? _error;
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

  /// An empty search lists every member, so names are always in view.
  Future<void> _search(String q) async {
    final seq = ++_seq;
    final r = await widget.repo.search(q, limit: 200);
    if (mounted && seq == _seq) setState(() => _results = r);
  }

  Future<void> _submit(String q) async {
    final m = await widget.repo.byCode(q);
    if (!mounted) return;
    if (m != null) {
      Navigator.pop(context, PickMember(m));
    } else {
      await _search(q);
      if (mounted && _results.length == 1) Navigator.pop(context, PickMember(_results.first));
    }
  }

  void _startAdding() {
    final q = _query.text.trim();
    final digits = Member.digits(q);
    setState(() {
      _adding = true;
      if (digits.length >= 8 && digits.length == q.replaceAll(' ', '').length) {
        _phone.text = q;
      } else if (q.isNotEmpty) {
        _name.text = q;
      }
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final phone = _phone.text.trim();
    if (name.isEmpty) return setState(() => _error = 'Enter a name');
    if (phone.isNotEmpty && Member.digits(phone).length < 8) return setState(() => _error = 'Phone number looks short');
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
      email: _email.text.trim().isEmpty ? null : _email.text.trim(),
      cardCode: card.isEmpty ? null : card,
      discountBp: discount,
    );
    await widget.repo.save(m);
    if (mounted) Navigator.pop(context, PickMember(m));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_adding ? 'New member' : 'Member'),
      content: SizedBox(
        width: 440,
        child: _adding ? _form() : _finder(),
      ),
      actions: _adding
          ? [
              TextButton(onPressed: () => setState(() => _adding = false), child: const Text('Back')),
              FilledButton(key: const Key('member-save'), onPressed: _save, child: const Text('Save and add')),
            ]
          : [
              if (widget.current != null)
                TextButton(
                    key: const Key('member-remove'),
                    onPressed: () => Navigator.pop(context, RemoveMember()),
                    child: Text('Remove ${widget.current!.name}')),
              TextButton(key: const Key('member-new'), onPressed: _startAdding, child: const Text('New member')),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            ],
    );
  }

  Widget _finder() => Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
          key: const Key('member-search'),
          controller: _query,
          autofocus: true,
          decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search), hintText: 'Phone, member card or name'),
          onChanged: _search,
          onSubmitted: _submit,
        ),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: _results.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(_query.text.trim().isEmpty ? 'No members yet. Tap New member to add one.' : 'No member found'),
                )
              : ListView.separated(
                  key: const Key('member-list'),
                  shrinkWrap: true,
                  itemCount: _results.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final m = _results[i];
                    final t = Theme.of(context).textTheme;
                    return ListTile(
                      key: Key('member-${m.id}'),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      leading: CircleAvatar(child: Text(m.name.isEmpty ? '?' : m.name.characters.first.toUpperCase())),
                      title: Text(m.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      subtitle: Text([m.phone, m.cardCode].whereType<String>().join(' · ')),
                      trailing: m.discountBp > 0
                          ? Chip(
                              key: Key('member-discount-${m.id}'),
                              label: Text('${m.discountText} off'),
                              visualDensity: VisualDensity.compact)
                          : null,
                      selected: widget.current?.id == m.id,
                      onTap: () => Navigator.pop(context, PickMember(m)),
                    );
                  },
                ),
        ),
      ]);

  Widget _form() => Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
            key: const Key('member-name'),
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name')),
        const SizedBox(height: 8),
        TextField(
            key: const Key('member-phone'),
            controller: _phone,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(labelText: 'Mobile')),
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
Future<bool> confirmAge(BuildContext context, {required String item, required DateTime today}) async {
  final by = adultBornBy(today);
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final r = await showDialog<bool>(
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
        const Text('Ask anyone who looks under 25 for photo ID.'),
      ]),
      actions: [
        TextButton(key: const Key('age-refuse'), onPressed: () => Navigator.pop(ctx, false), child: const Text('Refuse, remove item')),
        FilledButton(key: const Key('age-ok'), onPressed: () => Navigator.pop(ctx, true), child: const Text('ID checked, 18+')),
      ],
    ),
  );
  return r ?? false;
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
