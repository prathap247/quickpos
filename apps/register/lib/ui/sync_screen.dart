import 'package:material_ui/material_ui.dart';

import '../receipt/receipt_builder.dart';
import '../services.dart';
import '../sync/sync_service.dart';
import 'shift_gate.dart';
import 'theme.dart';

/// Cloud icon in the register's top bar: synced, sending, offline or
/// not set up. Opens the sync screen.
class SyncIndicator extends StatelessWidget {
  const SyncIndicator({super.key, required this.services, this.session});
  final RegisterServices services;
  final RegisterSession? session;

  @override
  Widget build(BuildContext context) {
    final sync = services.sync!;
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: sync.status,
      builder: (context, s, _) {
        final (icon, tip) = !s.configured
            ? (Icons.cloud_off_outlined, 'Not connected to a server')
            : s.error != null
                ? (Icons.cloud_off, 'Offline: ${s.pending} waiting to send')
                : s.pending > 0 || s.running
                    ? (Icons.cloud_upload_outlined, '${s.pending} waiting to send')
                    : (Icons.cloud_done_outlined, 'Synced');
        final warn = s.error != null || s.failed > 0;
        return IconButton(
          key: const Key('open-sync'),
          tooltip: tip,
          icon: Badge(
            isLabelVisible: s.pending > 0 || s.failed > 0,
            label: Text('${s.failed > 0 ? s.failed : s.pending}'),
            backgroundColor: s.failed > 0 ? lossColor : null,
            child: Icon(icon, color: warn ? lossColor : null),
          ),
          onPressed: () => Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => SyncScreen(sync: sync, canEdit: session?.staff.role.canManage ?? true))),
        );
      },
    );
  }
}

/// Server address and store, sync status, what is waiting, and anything
/// the server refused.
class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key, required this.sync, this.canEdit = true});
  final SyncService sync;

  /// Managers and owners change the server settings; anyone can sync now.
  final bool canEdit;

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  final _url = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _till = TextEditingController(text: 'Till 1');
  SyncConfig? _config;
  String? _message;
  bool _busy = false;
  List<(String, String)> _failures = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _url.dispose();
    _email.dispose();
    _password.dispose();
    _till.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final c = await widget.sync.config();
    await widget.sync.refreshCounts();
    final f = await widget.sync.failures();
    if (!mounted) return;
    setState(() {
      _config = c;
      if (c != null) _url.text = c.url;
      _failures = f;
    });
  }

  String? get _invalid {
    final u = Uri.tryParse(_url.text.trim());
    if (_url.text.trim().isEmpty) return null;
    if (u == null || !(u.isScheme('https') || u.isScheme('http')) || u.host.isEmpty) {
      return 'Server address must start with https://';
    }
    return null;
  }

  bool get _canConnect =>
      _invalid == null &&
      _url.text.trim().isNotEmpty &&
      _email.text.trim().isNotEmpty &&
      _password.text.isNotEmpty &&
      _till.text.trim().isNotEmpty;

  Future<void> _run(Future<String?> Function() job) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    String? m;
    try {
      m = await job();
    } catch (e) {
      m = 'That did not work ($e). Check the connection and try again.';
    }
    // The screen must unlock even if reading the status fails too.
    final c = await widget.sync.config().catchError((Object _) => _config);
    final f = await widget.sync.failures().catchError((Object _) => _failures);
    if (mounted) {
      setState(() {
        _busy = false;
        _message = m;
        _config = c;
        _failures = f;
      });
    }
  }

  Future<String?> _connect() async {
    final err = await widget.sync.connect(
        url: _url.text, email: _email.text, password: _password.text, deviceName: _till.text);
    _password.clear(); // never kept
    if (err != null) return err;
    return (await widget.sync.syncNow()).error ?? 'Connected and synced.';
  }

  Future<void> _disconnect() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Disconnect this till?'),
        content: const Text('Sales stay on this till and are sent after it is connected again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(key: const Key('sync-disconnect-yes'), onPressed: () => Navigator.pop(c, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (ok == true) {
      await _run(() async {
        await widget.sync.saveConfig(null);
        return 'Disconnected.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = _config;
    return Scaffold(
      appBar: AppBar(title: const Text('Sync')),
      body: ValueListenableBuilder<SyncStatus>(
        valueListenable: widget.sync.status,
        builder: (context, s, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              !s.configured
                  ? 'Not connected. Sales are kept on this till and will be sent once it is connected.'
                  : s.error != null
                      ? 'Offline. Will keep trying. ${s.error}'
                      : s.running
                          ? 'Syncing…'
                          : 'Connected to ${c?.storeName.isNotEmpty == true ? c!.storeName : 'the server'}. Syncs by itself every 10 seconds.',
              key: const Key('sync-state'),
              style: t.titleMedium?.copyWith(color: s.error != null ? lossColor : null),
            ),
            const SizedBox(height: 8),
            Text('Waiting to send: ${s.pending}', key: const Key('sync-pending')),
            Text('Last synced: ${s.lastSuccess == null ? 'never' : ReceiptBuilder.date(s.lastSuccess!)}'),
            if (c != null) Text('Server: ${c.url}', style: t.bodySmall),
            const SizedBox(height: 12),
            if (c != null)
              Wrap(spacing: 8, runSpacing: 8, children: [
                FilledButton.icon(
                  key: const Key('sync-now'),
                  onPressed: _busy ? null : () => _run(() async => (await widget.sync.syncNow()).error),
                  icon: const Icon(Icons.sync),
                  label: const Text('Sync now'),
                ),
                if (widget.canEdit)
                  OutlinedButton(
                    key: const Key('sync-disconnect'),
                    onPressed: _busy ? null : _disconnect,
                    child: const Text('Disconnect'),
                  ),
              ]),
            if (s.failed > 0) ...[
              const Divider(height: 32),
              Text('${s.failed} refused by the server', style: t.titleMedium?.copyWith(color: lossColor)),
              for (final (kind, error) in _failures)
                ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text(kind), subtitle: Text(error)),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  key: const Key('sync-retry-failed'),
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                            await widget.sync.retryFailed();
                            return (await widget.sync.syncNow()).error;
                          }),
                  child: const Text('Try refused items again'),
                ),
              ),
            ],
            if (c == null) ...[
              const Divider(height: 32),
              Text('Connect this till', style: t.titleMedium),
              const SizedBox(height: 4),
              const Text('The store owner signs in once. The till gets its own key; the password is not saved.'),
              const SizedBox(height: 12),
              if (!widget.canEdit)
                const Text('Ask a manager to connect this till.')
              else ...[
                TextField(
                  key: const Key('sync-url'),
                  controller: _url,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                      labelText: 'Server address', hintText: 'https://api.example.com.au', errorText: _invalid),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('sync-email'),
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autofillHints: const [AutofillHints.email],
                  decoration: const InputDecoration(labelText: 'Owner email'),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('sync-password'),
                  controller: _password,
                  obscureText: true,
                  autofillHints: const [AutofillHints.password],
                  decoration: const InputDecoration(labelText: 'Owner password'),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('sync-till'),
                  controller: _till,
                  decoration: const InputDecoration(labelText: 'Name for this till', hintText: 'Till 1'),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton(
                    key: const Key('sync-connect'),
                    onPressed: _busy || !_canConnect ? null : () => _run(_connect),
                    child: Text(_busy ? 'Connecting…' : 'Connect'),
                  ),
                ),
              ],
            ],
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_message!, key: const Key('sync-message')),
              ),
          ],
        ),
      ),
    );
  }
}
