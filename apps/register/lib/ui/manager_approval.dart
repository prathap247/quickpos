import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/staff_repository.dart';
import '../domain/staff.dart';

/// A manager or owner approves an action. If the person logged in is one,
/// they approve it themselves; otherwise a manager enters their PIN.
/// Returns the approving staff member, or null if cancelled.
Future<Staff?> approveByManager(BuildContext context,
    {required StaffRepository repo, Staff? current, required String action}) async {
  if (current != null && current.role.canManage) return current;
  return showDialog<Staff>(context: context, builder: (_) => _ApprovalDialog(repo: repo, action: action));
}

class _ApprovalDialog extends StatefulWidget {
  const _ApprovalDialog({required this.repo, required this.action});
  final StaffRepository repo;
  final String action;

  @override
  State<_ApprovalDialog> createState() => _ApprovalDialogState();
}

class _ApprovalDialogState extends State<_ApprovalDialog> {
  final _pin = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  bool _checking = false;

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    try {
      await _checkPin();
    } finally {
      _checking = false;
    }
  }

  Future<void> _checkPin() async {
    final s = await widget.repo.byPin(_pin.text.trim());
    if (!mounted) return;
    if (s == null) {
      setState(() => _error = 'PIN not recognised');
    } else if (!s.role.canManage) {
      setState(() => _error = '${s.name} is not a manager');
    } else {
      Navigator.of(context).pop(s);
    }
    _pin.clear();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Manager approval'),
        content: SizedBox(
          width: 320,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(widget.action),
            const SizedBox(height: 12),
            TextField(
              key: const Key('manager-pin'),
              controller: _pin,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: pinLength,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(labelText: 'Manager PIN', errorText: _error),
              // PINs are 4 digits: the fourth one checks it, no Enter needed.
              onChanged: (v) {
                if (v.length == pinLength) _check();
              },
              onSubmitted: (_) => _check(),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(key: const Key('manager-approve'), onPressed: _check, child: const Text('Approve')),
        ],
      );
}
