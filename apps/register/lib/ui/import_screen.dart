import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/money.dart';
import '../import/product_import.dart';
import 'theme.dart';

/// Loads the file the user picks. Swappable so tests need no file dialog.
typedef PickFile = Future<({String name, Uint8List bytes})?> Function();

Future<({String name, Uint8List bytes})?> pickWithDialog() async {
  final files = await FilePicker.pickFiles(
    dialogTitle: 'Choose a product file',
    type: FileType.custom,
    allowedExtensions: ['csv', 'xlsx'],
  );
  if (files.isEmpty) return null;
  final f = files.first;
  return (name: f.name, bytes: await f.readAsBytes());
}

Future<({String name, Uint8List bytes})> loadSample() async {
  final data = await rootBundle.load('assets/sample-products.csv');
  return (name: 'sample-products.csv', bytes: data.buffer.asUint8List());
}

/// Import products from a supplier's CSV or Excel file: pick, check the
/// column matches, review problems, then save. Nothing is saved until the
/// Import button is pressed.
class ImportScreen extends StatefulWidget {
  const ImportScreen({super.key, required this.importer, this.pick = pickWithDialog, this.sample = loadSample});
  final ProductImporter importer;
  final PickFile pick;
  final Future<({String name, Uint8List bytes})> Function() sample;

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  String? _fileName;
  List<List<String>>? _table;
  ColumnMapping? _map;
  ImportPlan? _plan;
  String? _error;
  bool _busy = false;
  bool _onlyProblems = true;

  Future<void> _load(Future<({String name, Uint8List bytes})?> source) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final file = await source;
      if (file == null) return;
      final table = readTable(file.name, file.bytes);
      if (table.length < 2) throw const FormatException('The file has no product rows under the header.');
      _fileName = file.name;
      _table = table;
      _map = ColumnMapping.detect(table.first);
      await _replan();
    } catch (e) {
      setState(() {
        _error = e is FormatException ? e.message : 'Could not read the file: $e';
        _table = null;
        _plan = null;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _replan() async {
    final map = _map!;
    final plan = map.hasRequired ? await widget.importer.plan(_table!, map) : null;
    if (mounted) setState(() => _plan = plan);
  }

  Future<void> _import() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final int n;
    try {
      n = await widget.importer.apply(_plan!);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'The products were not saved ($e). Nothing was changed; try again.';
        });
      }
      return;
    }
    if (!mounted) return;
    Navigator.of(context).pop(n);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Import products')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Use a CSV or Excel (.xlsx) file with one product per row and a header row. '
              'Columns can be in any order. Cost is ex GST; sell price includes GST.',
              style: t.bodyMedium),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 8, children: [
            FilledButton.icon(
              key: const Key('pick-file'),
              onPressed: _busy ? null : () => _load(widget.pick()),
              icon: const Icon(Icons.upload_file),
              label: const Text('Choose file'),
            ),
            OutlinedButton(
              key: const Key('use-sample'),
              onPressed: _busy ? null : () => _load(widget.sample()),
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
              child: const Text('Try the sample file'),
            ),
          ]),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, key: const Key('import-error'), style: const TextStyle(color: lossColor)),
          ],
          if (_table != null) ...[
            const SizedBox(height: 20),
            Text('$_fileName · ${_table!.length - 1} rows', style: t.titleMedium),
            const SizedBox(height: 8),
            _mappingCard(context),
          ],
          if (_plan != null) ...[
            const SizedBox(height: 16),
            _summary(context, _plan!),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Show only rows with problems'),
              value: _onlyProblems,
              onChanged: (v) => setState(() => _onlyProblems = v),
            ),
            ..._rows(context, _plan!),
            const SizedBox(height: 16),
            FilledButton(
              key: const Key('do-import'),
              onPressed: _busy || _plan!.valid.isEmpty ? null : _import,
              child: Text('Import ${_plan!.valid.length} products'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _mappingCard(BuildContext context) {
    final headers = _table!.first;
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Matched columns', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          for (final f in ImportField.values)
            Row(children: [
              Expanded(child: Text(f.label + (f == ImportField.name || f == ImportField.price ? ' *' : ''))),
              Expanded(
                child: DropdownButton<int?>(
                  key: Key('map-${f.name}'),
                  isExpanded: true,
                  value: _map![f],
                  items: [
                    const DropdownMenuItem<int?>(value: null, child: Text('Not in file')),
                    for (var i = 0; i < headers.length; i++)
                      DropdownMenuItem<int?>(value: i, child: Text(headers[i].isEmpty ? 'Column ${i + 1}' : headers[i])),
                  ],
                  onChanged: (v) {
                    setState(() => _map = _map!.withField(f, v));
                    _replan();
                  },
                ),
              ),
            ]),
          if (!_map!.hasRequired)
            const Text('Choose the columns for product name and sell price.', style: TextStyle(color: lossColor)),
        ]),
      ),
    );
  }

  Widget _summary(BuildContext context, ImportPlan plan) {
    Widget chip(String label, int n, Color? color) => Chip(
          label: Text('$n $label'),
          side: BorderSide(color: color ?? Colors.grey),
        );
    return Wrap(spacing: 8, runSpacing: 8, children: [
      chip('new', plan.creates, profitColor),
      chip('updated', plan.updates, null),
      chip('with warnings', plan.warnings, Colors.orange),
      chip('skipped', plan.skipped, lossColor),
    ]);
  }

  Iterable<Widget> _rows(BuildContext context, ImportPlan plan) sync* {
    final rows = _onlyProblems
        ? plan.rows.where((r) => r.errors.isNotEmpty || r.warnings.isNotEmpty)
        : plan.rows;
    if (rows.isEmpty) {
      yield const Padding(padding: EdgeInsets.all(8), child: Text('No problems found.'));
      return;
    }
    for (final r in rows) {
      final p = r.product;
      final title = p == null
          ? 'Line ${r.line}: skipped'
          : 'Line ${r.line}: ${p.name} · ${formatCents(p.priceCents)}'
              '${r.action == RowAction.update ? ' (updates existing)' : ''}';
      yield ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          r.errors.isNotEmpty ? Icons.block : (r.warnings.isNotEmpty ? Icons.warning_amber : Icons.check_circle_outline),
          color: r.errors.isNotEmpty ? lossColor : (r.warnings.isNotEmpty ? Colors.orange : profitColor),
        ),
        title: Text(title),
        subtitle: r.errors.isEmpty && r.warnings.isEmpty ? null : Text([...r.errors, ...r.warnings].join(' · ')),
      );
    }
  }
}
