import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../hardware/payment_terminal.dart';

/// What happened on the card machine, as far as the register knows.
class CardOutcome {
  const CardOutcome(this.result, {this.confirmedManually = false});
  final TerminalResult result;
  final bool confirmedManually;
}

/// Sends the amount to the card machine and waits. Declined: the cashier
/// chooses to try again or pay another way. Connection lost: the cashier
/// reads the card machine's screen or slip and says whether it was
/// approved. Nothing is retried automatically, so it can never loop.
class CardPaymentDialog extends StatefulWidget {
  const CardPaymentDialog({
    super.key,
    required this.terminal,
    required this.amountCents,
    required this.newReference,
    this.moto = false,
    this.refund = false,
    this.cashOutCents = 0,
  });
  final PaymentTerminal terminal;
  final int amountCents;

  /// EFTPOS cash out charged on top of [amountCents].
  final int cashOutCents;
  final String Function() newReference;
  final bool moto;

  /// Money back to the customer's card instead of a purchase.
  final bool refund;

  @override
  State<CardPaymentDialog> createState() => _CardPaymentDialogState();
}

enum _State { waiting, refused, lost, standalone }

/// The machine behind a switchable terminal.
PaymentTerminal _actual(PaymentTerminal t) => t is SwitchableTerminal ? t.current : t;

class _CardPaymentDialogState extends State<CardPaymentDialog> {
  var _state = _State.waiting;
  TerminalResult? _last;
  int _attempt = 0;
  final _auth = TextEditingController();

  @override
  void initState() {
    super.initState();
    _send();
  }

  @override
  void dispose() {
    _auth.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final actual = _actual(widget.terminal);
    if (actual is StandaloneTerminal ||
        (widget.moto && actual is LinklyCloudTerminal && actual.keysPhoneOrdersByHand) ||
        (widget.moto && actual is TyroTerminal && actual.keysPhoneOrdersByHand)) {
      setState(() => _state = _State.standalone);
      return;
    }
    final attempt = ++_attempt;
    setState(() => _state = _State.waiting);
    TerminalOutcome outcome;
    TerminalResult? r;
    try {
      r = widget.refund
          ? await widget.terminal.refund(amountCents: widget.amountCents, reference: widget.newReference())
          : await widget.terminal.purchase(
              amountCents: widget.amountCents,
              reference: widget.newReference(),
              moto: widget.moto,
              cashOutCents: widget.cashOutCents);
      outcome = r.outcome;
    } catch (_) {
      // A driver fault is treated like a lost connection: the cashier checks
      // the machine's screen, so a payment that went through is never charged twice.
      outcome = TerminalOutcome.connectionLost;
    }
    // An answer that arrives after the cashier gave up waiting is ignored;
    // the cashier is already checking the machine by hand.
    if (!mounted || attempt != _attempt || _state != _State.waiting) return;
    switch (outcome) {
      case TerminalOutcome.approved:
        Navigator.of(context).pop(CardOutcome(r!));
      case TerminalOutcome.declined || TerminalOutcome.cancelled:
        setState(() {
          _last = r;
          _state = _State.refused;
        });
      case TerminalOutcome.connectionLost:
        setState(() => _state = _State.lost);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final amount = formatCents(widget.amountCents + widget.cashOutCents);
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(switch (_state) {
          _State.waiting => widget.refund ? 'Card refund $amount' : 'Card $amount',
          _State.refused => 'Not approved',
          _State.lost => 'No answer from the card machine',
          // The amount is shown large below, so the title doesn't repeat it.
          _State.standalone => widget.refund ? 'Card refund' : 'Card payment',
        }),
        content: SizedBox(
          width: 380,
          child: switch (_state) {
            _State.waiting => _waiting(t),
            _State.refused => Text(
                '${_last?.message ?? 'Declined'}. Ask the customer to try again or to pay another way.',
                key: const Key('card-refused')),
            _State.lost => _lost(t),
            _State.standalone => _standaloneView(t),
          },
        ),
        actions: switch (_state) {
          _State.standalone => [
              TextButton(
                key: const Key('standalone-declined'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Declined'),
              ),
              FilledButton(
                key: const Key('standalone-approved'),
                onPressed: () => Navigator.of(context).pop(CardOutcome(TerminalResult(TerminalOutcome.approved,
                    authCode: _auth.text.trim().isEmpty ? null : _auth.text.trim()))),
                child: const Text('Approved'),
              ),
            ],
          _State.waiting => [
              TextButton(
                key: const Key('card-no-answer'),
                onPressed: () => setState(() => _state = _State.lost),
                child: const Text('Card machine not responding'),
              ),
            ],
          _State.refused => [
              TextButton(
                key: const Key('card-other'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Pay another way'),
              ),
              FilledButton(key: const Key('card-retry'), onPressed: _send, child: const Text('Try again')),
            ],
          _State.lost => [
              TextButton(
                key: const Key('manual-declined'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Not approved'),
              ),
              FilledButton(
                key: const Key('manual-approved'),
                onPressed: () => Navigator.of(context).pop(CardOutcome(
                  TerminalResult(TerminalOutcome.approved,
                      authCode: _auth.text.trim().isEmpty ? null : _auth.text.trim()),
                  confirmedManually: true,
                )),
                child: const Text('It says APPROVED'),
              ),
            ],
        },
      ),
    );
  }

  Widget _waiting(TextTheme t) {
    final term = _actual(widget.terminal);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 8),
      const Center(child: CircularProgressIndicator()),
      const SizedBox(height: 16),
      Text(
        widget.moto ? 'Key the card details on the card machine.' : 'Customer taps, inserts or swipes on the card machine.',
        textAlign: TextAlign.center,
      ),
      if (term is TyroTerminal)
        ValueListenableBuilder<TyroPrompt?>(
          valueListenable: term.prompt,
          builder: (_, p, _) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (p?.status != null) ...[
              const SizedBox(height: 12),
              Text(p!.status!, key: const Key('tyro-status-line'), textAlign: TextAlign.center, style: t.titleMedium),
            ],
            if (p?.question != null) ...[
              const Divider(height: 24),
              Text(p!.question!, key: const Key('tyro-question'), textAlign: TextAlign.center, style: t.titleMedium),
              const SizedBox(height: 8),
              Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
                for (final o in p.options)
                  FilledButton(key: Key('tyro-answer-$o'), onPressed: () => term.answer(o), child: Text(o)),
              ]),
            ],
          ]),
        ),
      if (term is SimulatedTerminal && term.interactive) ...[
        const Divider(height: 32),
        Text('Simulated card machine', style: t.labelLarge, textAlign: TextAlign.center),
        const SizedBox(height: 8),
        Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
          FilledButton.tonal(
              key: const Key('sim-approve'),
              onPressed: () => term.answer(TerminalOutcome.approved),
              child: const Text('Approve')),
          FilledButton.tonal(
              key: const Key('sim-decline'),
              onPressed: () => term.answer(TerminalOutcome.declined),
              child: const Text('Decline')),
          FilledButton.tonal(
              key: const Key('sim-lost'),
              onPressed: () => term.answer(TerminalOutcome.connectionLost),
              child: const Text('Lose connection')),
        ]),
      ],
    ]);
  }

  Widget _standaloneView(TextTheme t) =>
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(widget.refund ? 'Key this refund on the card machine:' : 'Key this amount on the card machine:'),
        const SizedBox(height: 8),
        Text(formatCents(widget.amountCents + widget.cashOutCents),
            key: const Key('standalone-amount'), textAlign: TextAlign.center, style: t.displaySmall),
        if (widget.cashOutCents > 0)
          Text('Purchase ${formatCents(widget.amountCents)} + cash out ${formatCents(widget.cashOutCents)}. '
              'Use the machine\'s cash out option, or key the full amount.',
              key: const Key('standalone-cashout'), textAlign: TextAlign.center),
        const SizedBox(height: 8),
        Text(widget.moto
            ? 'Phone order: key the card details on the machine.'
            : 'When the machine shows APPROVED or prints the slip, press Approved.'),
        const SizedBox(height: 12),
        TextField(
          key: const Key('manual-auth'),
          controller: _auth,
          decoration: const InputDecoration(labelText: 'Auth code from the slip (optional)'),
        ),
      ]);

  Widget _lost(TextTheme t) => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Look at the card machine screen or its printed slip for '
            '${formatCents(widget.amountCents + widget.cashOutCents)}.'),
        const SizedBox(height: 8),
        const Text('Only press "It says APPROVED" if you can see it was approved. '
            'If you are not sure, choose Not approved and take payment again.'),
        const SizedBox(height: 12),
        TextField(
          key: const Key('manual-auth'),
          controller: _auth,
          decoration: const InputDecoration(labelText: 'Auth code from the slip (optional)'),
        ),
      ]);
}
