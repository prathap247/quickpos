import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../domain/basket.dart';
import '../domain/scale_barcode.dart';
import 'theme.dart';

/// Result of editing a basket line. quantity 0 means remove the line.
class LineEdit {
  const LineEdit(this.quantity, this.unitPriceCents);
  final int quantity;
  final int unitPriceCents;
}

/// Lets the cashier change quantity and unit price, showing cost, sell price
/// and profit % live. Selling below cost needs an explicit confirmation.
class LineEditDialog extends StatefulWidget {
  const LineEditDialog({super.key, required this.line});
  final BasketLine line;

  @override
  State<LineEditDialog> createState() => _LineEditDialogState();
}

class _LineEditDialogState extends State<LineEditDialog> {
  late int _qty = widget.line.quantity;
  late final _price =
      TextEditingController(text: _plain(widget.line.unitPriceCents));
  bool _allowBelowCost = false;

  static String _plain(int c) => '${c ~/ 100}.${(c % 100).toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.line;
    final price = parseDollars(_price.text);
    final below = price != null &&
        isBelowCost(priceCents: price, costCents: l.costCents, gstFree: l.gstFree);
    final margin = price == null
        ? null
        : marginBasisPoints(
            priceCents: price, costCents: l.costCents, gstFree: l.gstFree);
    final canSave = price != null && _qty > 0 && (!below || _allowBelowCost);
    final text = Theme.of(context).textTheme;

    return AlertDialog(
      title: Text(l.name),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.line.isWeighed)
              Text('Weight ${formatKg(widget.line.weightGrams!)}', key: const Key('line-weight'), style: text.titleMedium)
            else
              Row(children: [
                Text('Quantity', style: text.titleMedium),
                const Spacer(),
                IconButton.filledTonal(
                  key: const Key('qty-minus'),
                  onPressed: _qty > 1 ? () => setState(() => _qty--) : null,
                  icon: const Icon(Icons.remove),
                ),
                SizedBox(
                  width: 56,
                  child: Text('$_qty',
                      key: const Key('qty-value'),
                      textAlign: TextAlign.center,
                      style: text.headlineSmall),
                ),
                IconButton.filledTonal(
                  key: const Key('qty-plus'),
                  onPressed: () => setState(() => _qty++),
                  icon: const Icon(Icons.add),
                ),
              ]),
            const SizedBox(height: 16),
            TextField(
              key: const Key('price-field'),
              controller: _price,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Unit price (inc GST)',
                prefixText: '\$',
                errorText: price == null ? 'Enter an amount like 4.50' : null,
                helperText: 'Shelf price ${formatCents(l.shelfPriceCents)}',
              ),
              onChanged: (_) => setState(() => _allowBelowCost = false),
            ),
            const SizedBox(height: 16),
            _Figures(
              cost: l.costCents,
              price: price,
              margin: margin,
              gstFree: l.gstFree,
            ),
            if (below) ...[
              const SizedBox(height: 8),
              CheckboxListTile(
                key: const Key('allow-below-cost'),
                contentPadding: EdgeInsets.zero,
                value: _allowBelowCost,
                onChanged: (v) => setState(() => _allowBelowCost = v ?? false),
                title: const Text('Sell below cost',
                    style: TextStyle(color: lossColor)),
                subtitle: const Text('This price loses money on the item.'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('remove-line'),
          onPressed: () =>
              Navigator.pop(context, LineEdit(0, l.unitPriceCents)),
          child: const Text('Remove'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('save-line'),
          onPressed:
              canSave ? () => Navigator.pop(context, LineEdit(_qty, price)) : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _Figures extends StatelessWidget {
  const _Figures(
      {required this.cost,
      required this.price,
      required this.margin,
      required this.gstFree});
  final int cost;
  final int? price;
  final int? margin;
  final bool gstFree;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget cell(String label, String value, {Color? color}) => Expanded(
          child: Column(children: [
            Text(label, style: text.labelMedium),
            Text(value,
                style: text.titleLarge?.copyWith(color: color)),
          ]),
        );
    final m = margin;
    return Row(children: [
      cell('Cost (ex GST)', formatCents(cost)),
      cell('Sell', price == null ? '—' : formatCents(price!)),
      cell('Profit', formatBasisPoints(m),
          color: m == null ? null : (m < 0 ? lossColor : profitColor)),
    ]);
  }
}
