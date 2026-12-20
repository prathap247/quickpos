import 'package:material_ui/material_ui.dart';

import '../data/staff_repository.dart';
import '../domain/staff.dart';
import 'problems.dart';

/// Managers add cashiers and reset their PINs; the owner manages everyone.
class StaffScreen extends StatefulWidget {
  const StaffScreen({super.key, required this.repo, required this.me, required this.newId});
  final StaffRepository repo;
  final Staff me;
  final String Function() newId;

  @override
  State<StaffScreen> createState() => _StaffScreenState();
}

class _StaffScreenState extends State<StaffScreen> {
  List<Staff> _staff = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await widget.repo.all();
    if (mounted) setState(() => _staff = s);
  }

  /// Roles this user may give or edit.
  List<StaffRole> get _roles =>
      widget.me.role == StaffRole.owner ? StaffRole.values : const [StaffRole.cashier];

  bool _canEdit(Staff s) => s.id == widget.me.id || _roles.contains(s.role);

  Future<void> _edit([Staff? s]) async {
    final saved = await showDialog<Staff>(
      context: context,
      builder: (_) => _StaffDialog(
        repo: widget.repo,
        existing: s,
        roles: s != null && !_roles.contains(s.role) ? [s.role] : _roles,
        isMe: s?.id == widget.me.id,
        newId: widget.newId,
      ),
    );
    if (saved != null) {
      try {
        await widget.repo.save(saved);
      } catch (e) {
        if (mounted) tellCashier('${saved.name} was not saved ($e). Try again.', context: context);
        return;
      }
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Staff')),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add-staff'),
        onPressed: () => _edit(),
        icon: const Icon(Icons.person_add_alt),
        label: const Text('Add staff'),
      ),
      body: ListView.separated(
        padding: const EdgeInsets.only(bottom: 88),
        itemCount: _staff.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (_, i) {
          final s = _staff[i];
          return ListTile(
            key: Key('staff-${s.id}'),
            enabled: _canEdit(s),
            leading: CircleAvatar(child: Text(s.name.isEmpty ? '?' : s.name[0].toUpperCase())),
            title: Text(s.name + (s.id == widget.me.id ? ' (you)' : '')),
            subtitle: Text(s.active ? s.role.label : '${s.role.label} · inactive'),
            trailing: _canEdit(s) ? const Icon(Icons.edit_outlined) : null,
            onTap: _canEdit(s) ? () => _edit(s) : null,
          );
        },
      ),
    );
  }
}

class _StaffDialog extends StatefulWidget {
  const _StaffDialog({
    required this.repo,
    required this.existing,
    required this.roles,
    required this.isMe,
    required this.newId,
  });
  final StaffRepository repo;
  final Staff? existing;
  final List<StaffRole> roles;
  final bool isMe;
  final String Function() newId;

  @override
  State<_StaffDialog> createState() => _StaffDialogState();
}

class _StaffDialogState extends State<_StaffDialog> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  final _pin = TextEditingController();
  late StaffRole _role = widget.existing?.role ?? widget.roles.first;
  late bool _active = widget.existing?.active ?? true;
  String? _nameError, _pinError;

  @override
  void dispose() {
    _name.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final pin = _pin.text.trim();
    final isNew = widget.existing == null;
    String? pinError;
    // Someone switched back on keeps their old PIN, which another person may
    // have taken since: ask for a new one.
    final reactivating = !isNew && !widget.existing!.active && _active;
    if (reactivating && pin.isEmpty) pinError = 'Give them a new PIN to switch them back on';
    if (pinError == null && (pin.isNotEmpty || isNew)) {
      if (!Staff.validPin(pin)) {
        pinError = 'Use exactly 4 digits';
      } else if (await widget.repo.pinTaken(pin, exceptId: widget.existing?.id)) {
        pinError = 'Someone else uses this PIN';
      }
    }
    final sameName = name.isNotEmpty &&
        (await widget.repo.all()).any((o) => o.active && o.id != widget.existing?.id && o.name.trim().toLowerCase() == name.toLowerCase());
    setState(() {
      _nameError = name.isEmpty
          ? 'Enter a name'
          : sameName
              ? 'Someone is already called $name. Add a surname or initial.'
              : null;
      _pinError = pinError;
    });
    if (_nameError != null || _pinError != null || !mounted) return;
    final out = isNew
        ? Staff.withPin(id: widget.newId(), name: name, role: _role, pin: pin)
        : widget.existing!.copyWith(name: name, role: _role, active: _active, pin: pin.isEmpty ? null : pin);
    Navigator.of(context).pop(out);
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.existing == null;
    return AlertDialog(
      title: Text(isNew ? 'Add staff' : 'Edit ${widget.existing!.name}'),
      content: SizedBox(
        width: 360,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            key: const Key('staff-name'),
            controller: _name,
            autofocus: isNew,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(labelText: 'Name', errorText: _nameError),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<StaffRole>(
            key: const Key('staff-role'),
            initialValue: _role,
            decoration: const InputDecoration(labelText: 'Role'),
            items: [for (final r in widget.roles) DropdownMenuItem(value: r, child: Text(r.label))],
            onChanged: widget.isMe ? null : (r) => setState(() => _role = r ?? _role),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('staff-pin'),
            controller: _pin,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: 4,
            decoration: InputDecoration(
              labelText: isNew ? 'PIN (4 digits)' : 'New PIN (leave blank to keep)',
              errorText: _pinError,
            ),
          ),
          if (!isNew && !widget.isMe)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Can log in'),
              value: _active,
              onChanged: (v) => setState(() => _active = v),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const Key('staff-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
