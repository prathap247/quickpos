import 'package:material_ui/material_ui.dart';

import '../core/cash.dart';
import '../core/money.dart';
import '../domain/shift.dart';

/// Count the drawer one denomination at a time: type how many of each
/// note and coin. Shows each row's value and the running total.
class CashCountEditor extends StatefulWidget {
  const CashCountEditor({super.key, required this.onChanged, this.initial = const CashCount()});
  final CashCount initial;
  final ValueChanged<CashCount> onChanged;

  @override
  State<CashCountEditor> createState() => _CashCountEditorState();
}

class _CashCountEditorState extends State<CashCountEditor> {
  static final _order = allDenominations.reversed.toList();
  late CashCount _count = widget.initial;
  late final _controllers = {
    for (final d in _order) d: TextEditingController(text: widget.initial.of(d) == 0 ? '' : '${widget.initial.of(d)}'),
  };

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _set(int d, String text) {
    setState(() => _count = _count.set(d, int.tryParse(text) ?? 0));
    widget.onChanged(_count);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(children: [
      Expanded(
        child: ListView.separated(
          itemCount: _order.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final d = _order[i];
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(children: [
                SizedBox(width: 64, child: Text(denominationLabel(d), style: t.titleMedium)),
                const Text('×  '),
                SizedBox(
                  width: 96,
                  child: TextField(
                    key: Key('count-$d'),
                    controller: _controllers[d],
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    textAlign: TextAlign.end,
                    decoration: const InputDecoration(hintText: '0'),
                    onChanged: (v) => _set(d, v.replaceAll(RegExp(r'\D'), '')),
                  ),
                ),
                const Spacer(),
                Text(formatCents(d * _count.of(d)), style: t.bodyLarge),
              ]),
            );
          },
        ),
      ),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: Row(children: [
          Text('Counted', style: t.titleLarge),
          const Spacer(),
          Text(formatCents(_count.totalCents), key: const Key('count-total'), style: t.headlineSmall),
        ]),
      ),
    ]);
  }
}
