import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/shift.dart';
import '../domain/staff.dart';
import 'cash_count_editor.dart';
import 'problems.dart';

/// Clock in: count the float in the drawer before the first sale.
class StartShiftScreen extends StatefulWidget {
  const StartShiftScreen({super.key, required this.staff, required this.onStart, required this.onCancel});
  final Staff staff;
  final Future<void> Function(CashCount float) onStart;
  final VoidCallback onCancel;

  @override
  State<StartShiftScreen> createState() => _StartShiftScreenState();
}

class _StartShiftScreenState extends State<StartShiftScreen> {
  CashCount _float = const CashCount();
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: widget.onCancel),
        title: Text('Start shift: ${widget.staff.name}'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('Count the float in the drawer.', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                Expanded(child: CashCountEditor(onChanged: (c) => setState(() => _float = c))),
                FilledButton(
                  key: const Key('start-shift'),
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          try {
                            await widget.onStart(_float);
                          } catch (e) {
                            if (context.mounted) {
                              tellCashier('Could not start the shift on this till ($e). Try again.', context: context);
                            }
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                  child: Text('Start shift with ${formatCents(_float.totalCents)} float'),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
