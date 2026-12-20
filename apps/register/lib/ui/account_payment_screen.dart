import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/member.dart';
import '../domain/sale.dart';
import '../services.dart';
import 'card_payment_dialog.dart';
import 'problems.dart';
import 'shift_gate.dart';

/// Pay later: a regular customer pays off what they owe on their account,
/// in cash, on card or by bank transfer. Saved as a bill with no goods.
class AccountPaymentScreen extends StatefulWidget {
  const AccountPaymentScreen({super.key, required this.services, required this.member, this.session});
  final RegisterServices services;
  final Member member;
  final RegisterSession? session;

  @override
  State<AccountPaymentScreen> createState() => _AccountPaymentScreenState();
}

class _AccountPaymentScreenState extends State<AccountPaymentScreen> {
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  int? _owed;
  bool _checking = true;
  String? _checkError;
  bool _busy = false;
  CompletedSale? _done;

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final sync = widget.services.sync;
    try {
      final owed = sync == null ? null : await sync.owedBy(widget.member.id);
      if (!mounted) return;
      setState(() {
        _owed = owed;
        _checking = false;
        _checkError = owed == null ? 'This till is not connected, so it can\'t check what they owe.' : null;
        if (owed != null && owed > 0) _amount.text = (owed / 100).toStringAsFixed(2);
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _checking = false;
          _checkError = 'Could not reach the server to check what they owe ($e). You can still take a payment.';
        });
      }
    }
  }

  int? get _cents {
    final c = parseDollars(_amount.text);
    return c == null || c <= 0 ? null : c;
  }

  Future<void> _take(Tender tender) async {
    final cents = _cents;
    if (cents == null || _busy) return;
    final svc = widget.services;
    String? reference = _reference.text.trim().isEmpty ? null : _reference.text.trim();
    String? cardLabel;
    var manual = false;
    if (tender == Tender.card) {
      final outcome = await showDialog<CardOutcome>(
        context: context,
        barrierDismissible: false,
        builder: (_) => CardPaymentDialog(terminal: svc.hardware.terminal, amountCents: cents, newReference: svc.newId),
      );
      if (outcome == null || !mounted) return;
      reference = outcome.result.authCode;
      cardLabel = outcome.result.cardLabel;
      manual = outcome.confirmedManually;
    }
    setState(() => _busy = true);
    try {
      final sale = svc.checkout.accountPayment(
        memberId: widget.member.id,
        memberName: widget.member.name,
        paid: SalePayment(
          id: svc.newId(),
          tender: tender,
          amountCents: cents,
          tenderedCents: tender == Tender.cash ? cents : null,
          reference: reference,
          cardLabel: cardLabel,
          confirmedManually: manual,
        ),
        number: await svc.sales.nextNumber(),
        shiftId: widget.session?.shift.id,
        staffId: widget.session?.staff.id,
        staffName: widget.session?.staff.name,
      );
      await svc.sales.save(sale);
      svc.sync?.nudge();
      if (tender == Tender.cash && !await svc.hardware.tryOpenDrawer() && mounted) {
        tellCashier(drawerProblem, context: context);
      }
      if (!await svc.hardware.tryPrint(svc.receipts.build(sale)) && mounted) {
        tellCashier(printerProblem, context: context);
      }
      if (mounted) setState(() => _done = sale);
    } catch (e) {
      if (mounted) tellCashier('Could not save the payment ($e). Nothing was saved; try again.', context: context);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final m = widget.member;
    final done = _done;
    return Scaffold(
      appBar: AppBar(title: const Text('Pay later account')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Text(m.name, style: t.headlineSmall),
            if (m.phone != null) Text(m.phone!, style: t.bodyMedium),
            const SizedBox(height: 16),
            if (done != null) ...[
              Text('Paid ${formatCents(done.payments.first.amountCents)}',
                  key: const Key('account-paid'), style: t.headlineMedium),
              if (_owed != null)
                Text('They now owe ${formatCents(_owed! - done.payments.first.amountCents)}.',
                    key: const Key('account-left')),
              const SizedBox(height: 16),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Done')),
            ] else ...[
              if (_checking)
                const LinearProgressIndicator()
              else if (_checkError != null)
                Text(_checkError!, key: const Key('account-check-error'))
              else
                Text(_owed! <= 0 ? 'They owe nothing.' : 'They owe ${formatCents(_owed!)}',
                    key: const Key('account-owes'), style: t.titleLarge),
              const SizedBox(height: 16),
              TextField(
                key: const Key('account-amount'),
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount they are paying', prefixText: '\$ '),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('account-reference'),
                controller: _reference,
                decoration: const InputDecoration(labelText: 'Bank reference (transfer only, optional)'),
              ),
              const SizedBox(height: 16),
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(
                  key: const Key('account-cash'),
                  onPressed: _cents == null || _busy ? null : () => _take(Tender.cash),
                  icon: const Icon(Icons.payments_outlined),
                  label: const Text('Cash'),
                ),
                FilledButton.icon(
                  key: const Key('account-card'),
                  onPressed: _cents == null || _busy ? null : () => _take(Tender.card),
                  icon: const Icon(Icons.credit_card),
                  label: const Text('Card'),
                ),
                OutlinedButton.icon(
                  key: const Key('account-transfer'),
                  onPressed: _cents == null || _busy ? null : () => _take(Tender.transfer),
                  icon: const Icon(Icons.account_balance_outlined),
                  label: const Text('Bank transfer'),
                ),
              ]),
            ],
          ]),
        ),
      ),
    );
  }
}
