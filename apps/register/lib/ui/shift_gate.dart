import 'package:material_ui/material_ui.dart';

import '../domain/basket.dart';
import '../domain/shift.dart';
import '../domain/staff.dart';
import '../hardware/hardware.dart';
import '../receipt/shift_report.dart';
import '../services.dart';
import 'end_shift_screen.dart';
import 'login_screen.dart';
import 'register_screen.dart';
import 'start_shift_screen.dart';
import 'problems.dart';

/// Who is on the till right now, and the open shift every sale belongs to.
class RegisterSession {
  const RegisterSession({required this.staff, required this.shift, required this.onLock, required this.onEndShift});
  final Staff staff;
  final Shift shift;
  final VoidCallback onLock;
  final VoidCallback onEndShift;
}

/// Login → count float → sell → lock or end shift → login.
/// One open shift per register. Locking keeps the shift and the basket for
/// the same person; anyone else takes over by counting the drawer to close
/// that shift, then starts their own.
class ShiftGate extends StatefulWidget {
  const ShiftGate({super.key, required this.services});
  final RegisterServices services;

  @override
  State<ShiftGate> createState() => _ShiftGateState();
}

enum _Stage { login, startShift, register, endShift }

class _ShiftGateState extends State<ShiftGate> {
  var _stage = _Stage.login;
  Staff? _staff;
  Shift? _shift;
  Shift? _ending;
  bool _handover = false;
  String? _notice;
  final _basket = Basket();

  RegisterServices get _svc => widget.services;

  @override
  void initState() {
    super.initState();
    _loadNotice();
  }

  @override
  void dispose() {
    _basket.dispose();
    super.dispose();
  }

  Future<void> _loadNotice() async {
    String? notice;
    if (_svc.demoHints) {
      notice = 'Demo PINs: Sam 1111 (cashier), Alex 2222 (manager), Owner 1234.';
    } else {
      final all = await _svc.staff!.all();
      if (all.any((s) => s.role == StaffRole.owner && s.active && s.checkPin(defaultOwnerPin))) {
        notice = 'The owner PIN is still $defaultOwnerPin. Log in as owner and change it under Staff.';
      }
    }
    if (mounted) setState(() => _notice = notice);
  }

  Future<String?> _onPin(String pin) async {
    final staff = await _svc.staff!.byPin(pin);
    if (staff == null) return 'PIN not recognised';
    if (await _svc.staff!.countWithPin(pin) > 1) {
      return 'Two staff share this PIN. Ask a manager to give one of them a new PIN.';
    }
    final open = await _svc.shifts!.openOn(_svc.registerId);
    if (open == null) {
      setState(() {
        _staff = staff;
        _stage = _Stage.startShift;
      });
    } else if (open.staffId == staff.id) {
      setState(() {
        _staff = staff;
        _shift = open;
        _stage = _Stage.register;
      });
    } else {
      // Someone else left their shift open. Anyone may take over the till by
      // counting the drawer to close that shift, then starting their own.
      if (!mounted) return null;
      final end = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text("${open.staffName}'s shift is still open"),
          content: Text('To take over this till, count the drawer to close ${open.staffName}\'s shift. '
              'Then you count your float and start your own shift.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Not now')),
            FilledButton(
                key: const Key('end-other-shift'),
                onPressed: () => Navigator.pop(c, true),
                child: Text("Close ${open.staffName}'s shift")),
          ],
        ),
      );
      if (end == true) {
        setState(() {
          _staff = staff;
          _ending = open;
          _handover = true;
          _stage = _Stage.endShift;
        });
      }
    }
    return null;
  }

  Future<void> _start(CashCount float) async {
    final shift = Shift(
      id: _svc.newId(),
      staffId: _staff!.id,
      staffName: _staff!.name,
      registerId: _svc.registerId,
      openedAt: _svc.clock(),
      opening: float,
    );
    await _svc.shifts!.open(shift);
    if (mounted) {
      setState(() {
        _shift = shift;
        _stage = _Stage.register;
      });
    }
  }

  void _lock() => setState(() {
        _staff = null;
        _shift = null;
        _stage = _Stage.login;
      });

  void _endShift() {
    if (!_basket.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Finish or clear the current sale before ending the shift.')));
      return;
    }
    setState(() {
      _ending = _shift;
      _stage = _Stage.endShift;
    });
  }

  Future<ReceiptDocument> _close(CashCount counted, int expected, String? note) async {
    final closed = _ending!.close(at: _svc.clock(), counted: counted, expectedCents: expected, note: note);
    await _svc.shifts!.close(closed);
    _svc.sync?.nudge();
    final report = ShiftReportBuilder(_svc.store).build(closed, await _svc.shifts!.totals(closed.id));
    if (!await _svc.hardware.tryPrint(report)) tellCashier('$printerProblem The shift report is still shown on screen.');
    return report;
  }

  void _afterClose() {
    _basket.clear();
    final next = _handover ? _staff : null;
    setState(() {
      _ending = null;
      _handover = false;
      _staff = next;
      _shift = null;
      _stage = next != null ? _Stage.startShift : _Stage.login;
    });
  }

  @override
  Widget build(BuildContext context) {
    return switch (_stage) {
      _Stage.login => LoginScreen(
          key: const ValueKey('login'),
          storeName: _svc.store.name,
          onPin: _onPin,
          notice: _notice,
        ),
      _Stage.startShift => StartShiftScreen(
          staff: _staff!,
          onStart: _start,
          onCancel: _lock,
        ),
      _Stage.register => RegisterScreen(
          key: ValueKey('register-${_shift!.id}'),
          services: _svc,
          basket: _basket,
          session: RegisterSession(staff: _staff!, shift: _shift!, onLock: _lock, onEndShift: _endShift),
        ),
      _Stage.endShift => EndShiftScreen(
          key: ValueKey('end-${_ending!.id}'),
          shift: _ending!,
          totals: () => _svc.shifts!.totals(_ending!.id),
          onClose: _close,
          onCancel: () => setState(() {
            // Back to selling if it was my shift; else back to login.
            if (_shift != null && _ending!.id == _shift!.id) {
              _stage = _Stage.register;
            } else {
              _staff = null;
              _stage = _Stage.login;
            }
            _ending = null;
            _handover = false;
          }),
          onDone: _afterClose,
        ),
    };
  }
}
