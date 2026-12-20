import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image/image.dart' as img;

import '../data/settings_repository.dart';
import '../domain/scale_barcode.dart';
import '../domain/store.dart';
import '../hardware/hardware.dart';
import '../domain/checkout.dart' show laneSetting;
import '../services.dart';
import '../hardware/display_server_stub.dart' if (dart.library.io) '../hardware/display_server_io.dart' as display;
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
  late final _lane = TextEditingController(text: '${s.checkout.lane}');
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
  int _cashOutMax = defaultCashOutMax;
  bool _display = false;
  final _lkUser = TextEditingController();
  final _lkPass = TextEditingController();
  final _lkCode = TextEditingController();
  bool _lkSandbox = false;
  String? _lkMessage;

  LinklyCloudTerminal? get _linkly => switch (s.hardware.terminal) { SwitchableTerminal t => t.linkly, _ => null };
  TyroTerminal? get _tyro => switch (s.hardware.terminal) { SwitchableTerminal t => t.tyro, _ => null };
  late final _tyMid = TextEditingController(text: _tyro?.settings.mid?.toString() ?? '');
  late final _tyTid = TextEditingController(text: _tyro?.settings.tid?.toString() ?? '');
  late final _tyKey = TextEditingController(text: _tyro?.settings.apiKey ?? '');
  late bool _tyTest = _tyro?.settings.test ?? false;
  String? _tyMessage;

  /// Pairs with the Tyro terminal and keeps the integration key on this till.
  Future<void> _pairTyro() async {
    final term = _tyro;
    final mid = int.tryParse(_tyMid.text.trim());
    final tid = int.tryParse(_tyTid.text.trim());
    if (term == null) return;
    if (mid == null || tid == null) {
      setState(() => _tyMessage = 'Type the merchant ID and terminal ID (numbers, from Tyro).');
      return;
    }
    setState(() {
      _busy = true;
      _tyMessage = 'Open the integration pairing menu on the terminal…';
    });
    try {
      final base = TyroSettings(test: _tyTest, apiKey: _tyKey.text.trim().isEmpty ? null : _tyKey.text.trim());
      final paired = await TyroTerminal.pair(term.bridge, base, mid: mid, tid: tid, onStatus: (m) {
        if (mounted) setState(() => _tyMessage = m);
      });
      await s.settings.set(tyroSetting, paired.toJson());
      term.settings = paired;
      _tyMessage = 'Paired. The till now sends card amounts to the Tyro terminal.';
    } on TyroException catch (e) {
      _tyMessage = e.message;
    } catch (e) {
      _tyMessage = 'Pairing failed ($e).';
    }
    if (mounted) setState(() => _busy = false);
  }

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
    s.settings.get(cashOutMaxSetting).then((v) {
      if (mounted) setState(() => _cashOutMax = int.tryParse(v ?? '') ?? defaultCashOutMax);
    });
    s.settings.get(customerDisplaySetting).then((v) {
      if (mounted) setState(() => _display = v == 'on');
    });
  }

  /// Pairs with the Linkly PIN pad and keeps the secret on this till.
  Future<void> _pairLinkly() async {
    final term = _linkly;
    if (term == null) return;
    setState(() {
      _busy = true;
      _lkMessage = null;
    });
    try {
      final paired = await LinklyCloudTerminal.pair(
          username: _lkUser.text.trim(), password: _lkPass.text, pairCode: _lkCode.text.trim(), sandbox: _lkSandbox);
      await s.settings.set(linklySetting, paired.toJson());
      term.settings = paired;
      _lkPass.clear();
      _lkMessage = 'Paired. The till now sends card amounts to the PIN pad.';
    } on LinklyException catch (e) {
      _lkMessage = e.message;
    } catch (e) {
      _lkMessage = 'Pairing failed ($e).';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  void dispose() {
    for (final c in [_name, _abn, _address, _phone, _footer, _host, _port, _lkUser, _lkPass, _lkCode, _tyMid, _tyTid, _tyKey]) {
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

  bool get _laneOk {
    final v = int.tryParse(_lane.text.trim());
    return v != null && v >= 1 && v <= 99;
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) return setState(() => _message = 'Enter the store name');
    if (!_laneOk) return setState(() => _message = 'The till (lane) number must be 1 to 99');
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      // Save first; the running till only switches once the settings are on disk.
      await s.settings.saveStore(_store);
      final lane = int.tryParse(_lane.text.trim());
      if (lane != null && lane >= 1 && lane <= 99) {
        await s.settings.set(laneSetting, '$lane');
        s.checkout.lane = lane;
      }
      await s.settings.set('auto_lock_minutes', '$_lockMinutes');
      await s.settings.set('scale_label', _scale.name);
      await s.settings.set(drawerOnPaySetting, _drawerOnPay ? 'pay' : 'complete');
      await s.settings.set(printReceiptsSetting, _printAll ? 'always' : 'ask');
      await s.settings.set(cashOutMaxSetting, '$_cashOutMax');
      await s.settings.set(customerDisplaySetting, _display ? 'on' : 'off');
      await setCustomerDisplay(s, on: _display);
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
            field('store-lane', _lane, 'Till (lane) number',
                type: TextInputType.number,
                helper: 'Printed before every bill number, like 01-000123. Give each till its own (1 to 99).',
                error: _laneOk ? null : 'A number from 1 to 99',
                onChanged: (_) => setState(() {})),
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
                  'Linkly connects the PIN pads of CBA, NAB, Westpac, ANZ and other banks: the till sends the amount, '
                  'so nothing is keyed twice. Tyro terminals connect the same way.',
                  style: t.bodySmall),
              if (_card == CardMachineMode.tyro) ...[
                const SizedBox(height: 12),
                if (_tyro == null || !_tyro!.bridge.available)
                  const Text('Tyro works in the installed Android, iPhone and Mac apps, not on Windows or in the browser '
                      'preview. Until then card payments work as standalone.')
                else ...[
                  Text(
                      _tyro!.settings.paired
                          ? 'Paired with Tyro terminal ${_tyro!.settings.tid}${_tyro!.settings.test ? ' (test system)' : ''}.'
                          : 'Not paired yet: card payments work as standalone until you pair.',
                      key: const Key('tyro-status'),
                      style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text('Tyro gives you the merchant ID (MID) and terminal ID (TID). On the terminal open '
                      'its integrated EFTPOS pairing menu (Tyro\'s set-up guide shows where), then tap Pair below.',
                      style: t.bodySmall),
                  const SizedBox(height: 8),
                  field('tyro-mid', _tyMid, 'Merchant ID (MID)'),
                  field('tyro-tid', _tyTid, 'Terminal ID (TID)'),
                  field('tyro-key', _tyKey, 'QuickPOS API key from Tyro (leave empty on the test system)'),
                  SwitchListTile(
                    key: const Key('tyro-test'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Tyro test system (terminal simulator)'),
                    value: _tyTest,
                    onChanged: (v) => setState(() => _tyTest = v),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                        key: const Key('tyro-pair'),
                        onPressed: _busy ? null : _pairTyro,
                        icon: const Icon(Icons.link),
                        label: Text(_tyro!.settings.paired ? 'Pair again' : 'Pair terminal')),
                  ),
                  if (_tyMessage != null)
                    Padding(padding: const EdgeInsets.only(top: 8), child: Text(_tyMessage!, key: const Key('tyro-message'))),
                ],
              ],
              if (_card == CardMachineMode.linkly) ...[
                const SizedBox(height: 12),
                if (_linkly == null)
                  const Text('Linkly works in the installed app, not in the browser preview.')
                else ...[
                  Text(
                      _linkly!.settings.paired
                          ? 'Paired with a Linkly PIN pad${_linkly!.settings.sandbox ? ' (test system)' : ''}.'
                          : 'Not paired yet: card payments work as standalone until you pair.',
                      key: const Key('linkly-status'),
                      style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text('On the PIN pad open the Linkly Cloud pairing menu to see the pair code. '
                      'The username and password come from your bank or Linkly.',
                      style: t.bodySmall),
                  const SizedBox(height: 8),
                  field('linkly-user', _lkUser, 'Linkly Cloud username'),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextField(
                      key: const Key('linkly-pass'),
                      controller: _lkPass,
                      obscureText: true,
                      decoration: const InputDecoration(labelText: 'Password'),
                    ),
                  ),
                  field('linkly-code', _lkCode, 'Pair code shown on the PIN pad'),
                  SwitchListTile(
                    key: const Key('linkly-sandbox'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Linkly test system (sandbox)'),
                    value: _lkSandbox,
                    onChanged: (v) => setState(() => _lkSandbox = v),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                        key: const Key('linkly-pair'),
                        onPressed: _busy ? null : _pairLinkly,
                        icon: const Icon(Icons.link),
                        label: Text(_linkly!.settings.paired ? 'Pair again' : 'Pair PIN pad')),
                  ),
                  if (_lkMessage != null)
                    Padding(
                        padding: const EdgeInsets.only(top: 8), child: Text(_lkMessage!, key: const Key('linkly-message'))),
                ],
              ],
              const SizedBox(height: 16),
              Text('EFTPOS cash out', style: t.titleSmall),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                key: const Key('cashout-max'),
                segments: const [
                  ButtonSegment(value: 0, label: Text('Off')),
                  ButtonSegment(value: 10000, label: Text('Up to \$100')),
                  ButtonSegment(value: 20000, label: Text('\$200')),
                  ButtonSegment(value: 50000, label: Text('\$500')),
                ],
                selected: {_cashOutMax},
                onSelectionChanged: (v) => setState(() => _cashOutMax = v.first),
              ),
              const SizedBox(height: 4),
              Text('The customer adds cash to a card payment; it comes out of the drawer and the end-of-shift count allows for it.',
                  style: t.bodySmall),
            ],
            const Divider(height: 40),
            Text('Customer display', style: t.titleMedium),
            SwitchListTile(
              key: const Key('customer-display'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Show the bill on a screen facing the customer'),
              subtitle: Text(s.hardware.display.address != null && _display
                  ? 'On a tablet or second screen on the shop Wi-Fi, open ${s.hardware.display.address}'
                  : 'Any tablet or spare screen with a web browser, on the same Wi-Fi as this till. '
                      'Shows items, the total, change and a QR code for the receipt.'),
              value: _display,
              onChanged: (v) => setState(() => _display = v),
            ),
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

/// Turns the customer display on or off for this till.
Future<void> setCustomerDisplay(RegisterServices s, {required bool on}) async {
  final current = s.hardware.display;
  if (on && current is NoCustomerDisplay) {
    final d = await display.startLocalDisplay();
    if (d != null) s.hardware.display = d;
  } else if (!on && current is! NoCustomerDisplay) {
    await display.stopLocalDisplay(current);
    s.hardware.display = const NoCustomerDisplay();
  }
}
