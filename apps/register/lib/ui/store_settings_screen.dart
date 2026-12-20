import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;

import '../data/settings_repository.dart';
import '../domain/scale_barcode.dart';
import '../domain/store.dart';
import '../hardware/hardware.dart';
import '../services.dart';
import 'import_screen.dart' show PickFile;

Future<({String name, Uint8List bytes})?> pickLogo() async {
  final files = await FilePicker.pickFiles(dialogTitle: 'Choose the store logo', type: FileType.image);
  if (files.isEmpty) return null;
  final f = files.first;
  return (name: f.name, bytes: await f.readAsBytes());
}

/// Logos are shrunk to receipt size (and stored as PNG) so settings stay small.
Uint8List? shrinkLogo(Uint8List bytes) {
  img.Image? image;
  try {
    image = img.decodeImage(bytes);
  } catch (_) {
    return null;
  }
  if (image == null) return null;
  final small = image.width > 384 ? img.copyResize(image, width: 384) : image;
  return img.encodePng(small);
}

/// Store details printed on receipts, and this till's receipt printer.
class StoreSettingsScreen extends StatefulWidget {
  const StoreSettingsScreen({super.key, required this.services, this.pickFile = pickLogo});
  final RegisterServices services;
  final PickFile pickFile;

  @override
  State<StoreSettingsScreen> createState() => _StoreSettingsScreenState();
}

class _StoreSettingsScreenState extends State<StoreSettingsScreen> {
  RegisterServices get s => widget.services;
  late final StoreInfo _start = s.store;
  late final _name = TextEditingController(text: _start.name);
  late final _abn = TextEditingController(text: _start.abn);
  late final _address = TextEditingController(text: _start.address ?? '');
  late final _phone = TextEditingController(text: _start.phone ?? '');
  late final _footer = TextEditingController(text: _start.footer);
  late Uint8List? _logo = _start.logoPng;
  late final PrinterSettings _p = s.networkPrinter?.settings ?? const PrinterSettings();
  late final _host = TextEditingController(text: _p.host ?? '');
  late final _port = TextEditingController(text: '${_p.port}');
  late int _columns = _p.columns;
  late bool _drawer = _p.openDrawer;
  String? _message;
  bool _busy = false;
  int _lockMinutes = 5;
  ScaleLabelValue _scale = ScaleLabelValue.price;
  bool _drawerOnPay = false;
  bool _printAll = false;
  late CardMachineMode? _card = switch (s.hardware.terminal) { SwitchableTerminal t => t.mode, _ => null };

  @override
  void initState() {
    super.initState();
    autoLockMinutes(s).then((m) {
      if (mounted) setState(() => _lockMinutes = m);
    });
    s.settings.get('scale_label').then((v) {
      if (mounted) setState(() => _scale = ScaleLabelValue.parse(v));
    });
    s.settings.get(drawerOnPaySetting).then((v) {
      if (mounted) setState(() => _drawerOnPay = v == 'pay');
    });
    s.settings.get(printReceiptsSetting).then((v) {
      if (mounted) setState(() => _printAll = v == 'always');
    });
  }

  @override
  void dispose() {
    for (final c in [_name, _abn, _address, _phone, _footer, _host, _port]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _blank(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();

  StoreInfo get _store => StoreInfo(
        name: _name.text.trim(),
        abn: _abn.text.trim(),
        address: _blank(_address),
        phone: _blank(_phone),
        footer: _footer.text.trim(),
        logoPng: _logo,
      );

  PrinterSettings get _printer => PrinterSettings(
      host: _blank(_host), port: int.tryParse(_port.text.trim()) ?? 9100, columns: _columns, openDrawer: _drawer);

  Future<void> _chooseLogo() async {
    final f = await widget.pickFile();
    if (f == null) return;
    final small = shrinkLogo(f.bytes);
    setState(() {
      if (small == null) {
        _message = 'That file is not a picture we can read. Try a PNG or JPEG.';
      } else {
        _logo = small;
        _message = null;
      }
    });
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return setState(() => _message = 'Enter the store name');
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      // Save first; the running till only switches once the settings are on disk.
      await s.settings.saveStore(_store);
      await s.settings.set('auto_lock_minutes', '$_lockMinutes');
      await s.settings.set('scale_label', _scale.name);
      await s.settings.set(drawerOnPaySetting, _drawerOnPay ? 'pay' : 'complete');
      await s.settings.set(printReceiptsSetting, _printAll ? 'always' : 'ask');
      final term = s.hardware.terminal;
      if (term is SwitchableTerminal && _card != null) await s.settings.set('card_machine', _card!.name);
      final np = s.networkPrinter;
      if (np != null) await s.settings.savePrinter(_printer);
      s.store = _store;
      if (term is SwitchableTerminal && _card != null) term.mode = _card!;
      if (np != null) np.settings = _printer;
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = 'Could not save the settings on this till ($e). Try again.';
        });
      }
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _test() async {
    final np = s.networkPrinter;
    if (np == null) return;
    setState(() => _busy = true);
    final old = np.settings;
    np.settings = _printer;
    String? err;
    try {
      err = await np.test(_store);
    } catch (e) {
      err = 'The test slip did not print ($e).';
    } finally {
      np.settings = old;
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _message = err ?? 'Test slip sent to the printer';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final abnOk = validAbn(_abn.text);
    Widget field(String key, TextEditingController c, String label,
            {TextInputType? type, String? helper, String? error, ValueChanged<String>? onChanged}) =>
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            key: Key(key),
            controller: c,
            keyboardType: type,
            onChanged: onChanged,
            decoration: InputDecoration(labelText: label, helperText: helper, errorText: error),
          ),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('Store and printer')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Text('On every receipt', style: t.titleMedium),
            const SizedBox(height: 12),
            field('store-name', _name, 'Store name'),
            field('store-abn', _abn, 'ABN',
                type: TextInputType.number,
                error: _abn.text.trim().isEmpty || abnOk ? null : 'This ABN does not pass the ATO check',
                helper: 'Needed for a valid tax invoice',
                onChanged: (_) => setState(() {})),
            field('store-address', _address, 'Address'),
            field('store-phone', _phone, 'Phone', type: TextInputType.phone),
            field('store-footer', _footer, 'Message at the bottom'),
            Row(children: [
              Container(
                width: 120,
                height: 64,
                alignment: Alignment.center,
                decoration: BoxDecoration(border: Border.all(color: Theme.of(context).dividerColor)),
                child: _logo == null
                    ? const Text('No logo')
                    : Image.memory(_logo!, key: const Key('store-logo-preview'), fit: BoxFit.contain),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                  key: const Key('store-logo'),
                  onPressed: _chooseLogo,
                  icon: const Icon(Icons.image_outlined),
                  label: Text(_logo == null ? 'Choose logo' : 'Change logo')),
              if (_logo != null)
                TextButton(onPressed: () => setState(() => _logo = null), child: const Text('Remove')),
            ]),
            const SizedBox(height: 8),
            Text('Printed in black and white at the top of the receipt.', style: t.bodySmall),
            const Divider(height: 40),
            Text('Lock the till when nobody uses it', style: t.titleMedium),
            const SizedBox(height: 8),
            SegmentedButton<int>(
              key: const Key('auto-lock'),
              segments: const [
                ButtonSegment(value: 0, label: Text('Never')),
                ButtonSegment(value: 2, label: Text('2 min')),
                ButtonSegment(value: 5, label: Text('5 min')),
                ButtonSegment(value: 10, label: Text('10 min')),
              ],
              selected: {_lockMinutes},
              onSelectionChanged: (v) => setState(() => _lockMinutes = v.first),
            ),
            const SizedBox(height: 4),
            Text('The sale and shift stay open; the cashier logs back in with their PIN.', style: t.bodySmall),
            const Divider(height: 40),
            Text('Scale labels carry', style: t.titleMedium),
            const SizedBox(height: 8),
            SegmentedButton<ScaleLabelValue>(
              key: const Key('scale-label'),
              segments: [for (final v in ScaleLabelValue.values) ButtonSegment(value: v, label: Text(v.label))],
              selected: {_scale},
              onSelectionChanged: (v) => setState(() => _scale = v.first),
            ),
            const SizedBox(height: 4),
            Text('For deli and produce labels that start with 2 (2F IIIII VVVVV C). Add the item code as a barcode on a product sold by weight.',
                style: t.bodySmall),
            const Divider(height: 40),
            Text('Print receipts', style: t.titleMedium),
            const SizedBox(height: 8),
            SegmentedButton<bool>(
              key: const Key('print-receipts'),
              segments: const [
                ButtonSegment(value: false, label: Text('Only when the customer asks')),
                ButtonSegment(value: true, label: Text('Every sale')),
              ],
              selected: {_printAll},
              onSelectionChanged: (v) => setState(() => _printAll = v.first),
            ),
            const SizedBox(height: 4),
            Text('Skipping paper saves a few seconds on every sale. The cashier taps Print receipt when a customer wants one '
                '(a customer can ask for a tax invoice for any sale).',
                style: t.bodySmall),
            const Divider(height: 40),
            Text('Cash drawer opens', style: t.titleMedium),
            const SizedBox(height: 8),
            SegmentedButton<bool>(
              key: const Key('drawer-when'),
              segments: const [
                ButtonSegment(value: false, label: Text('When a cash sale completes')),
                ButtonSegment(value: true, label: Text('As soon as Pay is tapped')),
              ],
              selected: {_drawerOnPay},
              onSelectionChanged: (v) => setState(() => _drawerOnPay = v.first),
            ),
            const SizedBox(height: 4),
            Text('The drawer plugs into the receipt printer, which kicks it open. Opening on Pay lets the cashier '
                'put the notes away while counting; every opening is still tied to a sale.',
                style: t.bodySmall),
            if (_card != null) ...[
              const Divider(height: 40),
              Text('Card machine', style: t.titleMedium),
              RadioGroup<CardMachineMode>(
                groupValue: _card,
                onChanged: (v) => setState(() => _card = v),
                child: Column(children: [
                  for (final m in CardMachineMode.values)
                    RadioListTile<CardMachineMode>(
                        key: Key('card-mode-${m.name}'), contentPadding: EdgeInsets.zero, value: m, title: Text(m.label)),
                ]),
              ),
              Text('Standalone works with any card machine: the cashier keys the amount on it and taps Approved. '
                  'Connected machines (Linkly, Tyro, Square) will be added here.',
                  style: t.bodySmall),
            ],
            const Divider(height: 40),
            Text('Receipt printer', style: t.titleMedium),
            const SizedBox(height: 4),
            if (s.networkPrinter == null)
              const Text('Printers work in the installed app, not in the browser preview.')
            else ...[
              Text('A network (LAN or Wi-Fi) ESC/POS printer. The cash drawer plugs into the printer.',
                  style: t.bodySmall),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    flex: 3, child: field('printer-host', _host, 'Printer IP address', helper: 'e.g. 192.168.1.50')),
                const SizedBox(width: 12),
                Expanded(child: field('printer-port', _port, 'Port', type: TextInputType.number)),
              ]),
              SegmentedButton<int>(
                key: const Key('printer-width'),
                segments: const [
                  ButtonSegment(value: 42, label: Text('80 mm paper')),
                  ButtonSegment(value: 32, label: Text('58 mm paper')),
                ],
                selected: {_columns},
                onSelectionChanged: (v) => setState(() => _columns = v.first),
              ),
              SwitchListTile(
                key: const Key('printer-drawer'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Open cash drawer on cash sales'),
                value: _drawer,
                onChanged: (v) => setState(() => _drawer = v),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                    key: const Key('printer-test'),
                    onPressed: _busy ? null : _test,
                    icon: const Icon(Icons.print_outlined),
                    label: const Text('Print a test slip')),
              ),
            ],
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_message!, key: const Key('store-message')),
              ),
            const SizedBox(height: 24),
            FilledButton(key: const Key('store-save'), onPressed: _busy ? null : _save, child: const Text('Save')),
          ]),
        ),
      ),
    );
  }
}
