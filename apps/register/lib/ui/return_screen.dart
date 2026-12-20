import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/gift_card.dart';
import '../domain/refund.dart';
import '../domain/sale.dart';
import '../services.dart';
import 'card_payment_dialog.dart';
import 'manager_approval.dart';
import 'shift_gate.dart';
import 'problems.dart';

/// Return goods from a past sale: pick lines and quantities, choose how the
/// money goes back, get a manager's approval, then refund and print.
/// To change a past sale, return the items and ring up a new sale.
class ReturnScreen extends StatefulWidget {
  const ReturnScreen({
    super.key,
    required this.services,
    required this.sale,
    this.alreadyReturned = const {},
    this.session,
  });
  final RegisterServices services;
  final CompletedSale sale;
  final Map<String, int> alreadyReturned;
  final RegisterSession? session;

  @override
  State<ReturnScreen> createState() => _ReturnScreenState();
}

class _ReturnScreenState extends State<ReturnScreen> {
  late final _req = ReturnRequest(widget.sale, alreadyReturned: widget.alreadyReturned);
  late Tender _method = _defaultMethod();
  bool _busy = false;

  /// Back the way it was paid where possible; cash otherwise.
  Tender _defaultMethod() {
    final paid = widget.sale.payments.map((p) => p.tender).toSet();
    for (final t in [Tender.account, Tender.ubereats, Tender.doordash, Tender.giftcard, Tender.card, Tender.transfer]) {
      if (paid.contains(t)) return t;
    }
    return Tender.cash;
  }

  List<Tender> get _methods {
    final paid = widget.sale.payments.map((p) => p.tender).toSet();
    return [
      Tender.cash,
      Tender.card,
      if (paid.contains(Tender.transfer)) Tender.transfer,
      if (paid.contains(Tender.ubereats)) Tender.ubereats,
      if (paid.contains(Tender.doordash)) Tender.doordash,
      // Store credit lives on the server, so the till must be connected.
      if (widget.services.sync != null || paid.contains(Tender.giftcard)) Tender.giftcard,
      // Bought on pay later: take it off what they owe.
      if (paid.contains(Tender.account) && widget.sale.memberId != null) Tender.account,
    ];
  }

  /// Back onto the gift card the customer paid with, or a new store credit code.
  late final String _creditCode = widget.sale.payments
          .where((p) => p.tender == Tender.giftcard && p.reference != null)
          .map((p) => p.reference!)
          .firstOrNull ??
      newGiftCardCode();

  int get _amount => _method == Tender.cash ? roundCash(_req.totalCents) : _req.totalCents;

  String _methodLabel(Tender t) => switch (t) {
        Tender.cash => 'Cash',
        Tender.card => 'Card',
        Tender.transfer => 'Bank transfer',
        Tender.ubereats => 'Via Uber Eats',
        Tender.doordash => 'Via DoorDash',
        Tender.giftcard => 'Store credit',
        Tender.account => 'Off their pay later account',
      };

  Future<void> _refund() async {
    if (_req.isEmpty || _busy) return;
    final svc = widget.services;
    final amount = _amount;
    var approvedBy = widget.session?.staff;
    if (svc.staff != null) {
      approvedBy = await approveByManager(context,
          repo: svc.staff!,
          current: widget.session?.staff,
          action: 'Refund ${formatCents(amount)} (${_methodLabel(_method)}) for bill ${billNo(widget.sale.number)}.');
      if (approvedBy == null || !mounted) return;
    }

    String? reference, cardLabel;
    var manual = false;
    if (_method == Tender.giftcard) reference = _creditCode;
    if (_method == Tender.card) {
      final outcome = await showDialog<CardOutcome>(
        context: context,
        barrierDismissible: false,
        builder: (_) => CardPaymentDialog(
            terminal: svc.hardware.terminal, amountCents: amount, newReference: svc.newId, refund: true),
      );
      if (outcome == null || !mounted) return;
      reference = outcome.result.authCode;
      cardLabel = outcome.result.cardLabel;
      manual = outcome.confirmedManually;
    }

    setState(() => _busy = true);
    try {
      final refund = svc.checkout.refund(
        _req,
        tender: _method,
        number: await svc.sales.nextNumber(),
        shiftId: widget.session?.shift.id,
        approvedBy: approvedBy?.id,
        reference: reference,
        cardLabel: cardLabel,
        confirmedManually: manual,
        memberId: _method == Tender.account ? widget.sale.memberId : null,
      );
      await svc.sales.save(refund);
      svc.sync?.nudge();
      final doc = svc.receipts.build(refund, originalNumber: widget.sale.number);
      // Drawer and printer faults are reported, never undo the saved refund.
      if (_method == Tender.cash && !await svc.hardware.tryOpenDrawer() && mounted) tellCashier(drawerProblem, context: context);
      if (!await svc.hardware.tryPrint(doc) && mounted) tellCashier(printerProblem, context: context);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Refund ${billNo(refund.number)} done'),
          content: Text(
            switch (_method) {
              Tender.cash => 'Give the customer ${formatCents(amount)} cash.',
              Tender.card => '${formatCents(amount)} refunded to the card.',
              Tender.transfer => 'Send ${formatCents(amount)} back to the customer by bank transfer.',
              Tender.ubereats || Tender.doordash => 'Refund ${formatCents(amount)} through ${_method.label}.',
              Tender.giftcard => '${formatCents(amount)} put on store credit $_creditCode. '
                  'The code is printed on the refund slip; give it to the customer.',
              Tender.account => '${formatCents(amount)} taken off what the customer owes.',
            },
            key: const Key('refund-done'),
          ),
          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
        ),
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not save the refund: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final lines = widget.sale.lines;
    return Scaffold(
      appBar: AppBar(
        title: Text('Return from bill ${billNo(widget.sale.number)}'),
        actions: [
          TextButton(
            key: const Key('return-all'),
            onPressed: _busy ? null : () => setState(_req.all),
            child: const Text('Return all'),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          Expanded(
            child: ListView.separated(
              itemCount: lines.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final l = lines[i];
                final max = _req.returnable(l);
                final q = _req.quantityOf(l);
                final returned = l.quantity - max;
                return ListTile(
                  key: Key('ret-line-${l.id}'),
                  enabled: max > 0,
                  title: Text(l.name),
                  subtitle: Text('${formatCents(l.unitPriceCents)} each · sold ${l.quantity}'
                      '${returned > 0 ? ' · returned $returned' : ''}'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      key: Key('ret-minus-${l.id}'),
                      onPressed: q > 0 && !_busy ? () => setState(() => _req.set(l, q - 1)) : null,
                      icon: const Icon(Icons.remove_circle_outline),
                    ),
                    SizedBox(
                        width: 28,
                        child: Text('$q', key: Key('ret-qty-${l.id}'), textAlign: TextAlign.center, style: t.titleMedium)),
                    IconButton(
                      key: Key('ret-plus-${l.id}'),
                      onPressed: q < max && !_busy ? () => setState(() => _req.set(l, q + 1)) : null,
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ]),
                );
              },
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final m in _methods)
                  ChoiceChip(
                    key: Key('refund-${m.name}'),
                    label: Text(_methodLabel(m)),
                    selected: _method == m,
                    onSelected: _busy ? null : (_) => setState(() => _method = m),
                  ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Text('Refund', style: t.titleLarge),
                const Spacer(),
                Text(formatCents(_amount), key: const Key('refund-amount'), style: t.headlineSmall),
              ]),
              if (_method == Tender.cash && _amount != _req.totalCents)
                Align(
                  alignment: Alignment.centerRight,
                  child: Text('Rounded from ${formatCents(_req.totalCents)}', style: t.bodySmall),
                ),
              const SizedBox(height: 12),
              FilledButton(
                key: const Key('do-refund'),
                onPressed: _req.isEmpty || _busy ? null : _refund,
                child: Text(_req.isEmpty ? 'Choose items to return' : 'Refund ${formatCents(_amount)}'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
