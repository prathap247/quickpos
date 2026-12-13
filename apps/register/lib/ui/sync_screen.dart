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
  final _store = TextEditingController();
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
    _store.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final c = await widget.sync.config();
    await widget.sync.refreshCounts();
    final f = await widget.sync.failures();
    if (!mounted) return;
    setState(() {
      _url.text = c?.url ?? '';
      _store.text = c?.storeId ?? '';
      _failures = f;
    });
  }

  SyncConfig? get _typed {
    final url = _url.text.trim(), store = _store.text.trim();
    if (url.isEmpty && store.isEmpty) return null;
    return SyncConfig(url, store);
  }

  String? get _invalid {
    final c = _typed;
    if (c == null) return null;
    final u = Uri.tryParse(c.url);
    if (u == null || !(u.isScheme('https') || u.isScheme('http')) || u.host.isEmpty) {
      return 'Server address must start with https://';
    }
    if (c.storeId.isEmpty) return 'Enter the store ID';
    return null;
  }

  Future<void> _run(Future<String?> Function() job) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final m = await job();
    final f = await widget.sync.failures();
    if (mounted) {
      setState(() {
        _busy = false;
        _message = m;
        _failures = f;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Sync')),
      body: ValueListenableBuilder<SyncStatus>(
        valueListenable: widget.sync.status,
        builder: (context, s, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              !s.configured
                  ? 'Not connected. Sales are kept on this register and will be sent once a server is set.'
                  : s.error != null
                      ? 'Offline. Will keep trying. Last error: ${s.error}'
                      : s.running
                          ? 'Syncing…'
                          : 'Connected.',
              key: const Key('sync-state'),
              style: t.titleMedium?.copyWith(color: s.error != null ? lossColor : null),
            ),
            const SizedBox(height: 8),
            Text('Waiting to send: ${s.pending}', key: const Key('sync-pending')),
            Text('Last synced: ${s.lastSuccess == null ? 'never' : ReceiptBuilder.date(s.lastSuccess!)}'),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('sync-now'),
              onPressed: !s.configured || _busy ? null : () => _run(() async => (await widget.sync.syncNow()).error),
              icon: const Icon(Icons.sync),
              label: const Text('Sync now'),
            ),
            if (s.failed > 0) ...[
              const Divider(height: 32),
              Text('${s.failed} refused by the server', style: t.titleMedium?.copyWith(color: lossColor)),
              for (final (kind, error) in _failures)
                ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text(kind), subtitle: Text(error)),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  key: const Key('sync-retry-failed'),
                  onPressed: _busy ? null : () => _run(() async {
                        await widget.sync.retryFailed();
                        return (await widget.sync.syncNow()).error;
                      }),
                  child: const Text('Try refused items again'),
                ),
              ),
            ],
            const Divider(height: 32),
            Text('Server', style: t.titleMedium),
            const SizedBox(height: 8),
            TextField(
              key: const Key('sync-url'),
              controller: _url,
              enabled: widget.canEdit,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Server address', hintText: 'https://api.example.com.au'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('sync-store'),
              controller: _store,
              enabled: widget.canEdit,
              decoration: const InputDecoration(labelText: 'Store ID'),
              onChanged: (_) => setState(() {}),
            ),
            if (_invalid != null) Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_invalid!, style: TextStyle(color: lossColor)),
            ),
            const SizedBox(height: 12),
            if (widget.canEdit)
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton(
                  key: const Key('sync-test'),
                  onPressed: _busy || _typed == null || _invalid != null
                      ? null
                      : () => _run(() async => await widget.sync.test(_typed!) ?? 'Server answered.'),
                  child: const Text('Test connection'),
                ),
                FilledButton(
                  key: const Key('sync-save'),
                  onPressed: _busy || _invalid != null
                      ? null
                      : () => _run(() async {
                            await widget.sync.saveConfig(_typed);
                            if (_typed == null) return 'Sync turned off.';
                            return (await widget.sync.syncNow()).error ?? 'Saved and synced.';
                          }),
                  child: const Text('Save'),
                ),
              ])
            else
              const Text('Ask a manager to change the server.'),
            if (_message != null) Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_message!, key: const Key('sync-message')),
            ),
          ],
        ),
      ),
    );
  }
}
