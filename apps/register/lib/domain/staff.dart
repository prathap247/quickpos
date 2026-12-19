import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

enum StaffRole {
  cashier('Cashier'),
  manager('Manager'),
  owner('Owner');

  const StaffRole(this.label);
  final String label;

  /// Managers and owners can end anyone's shift, manage staff and approve.
  bool get canManage => this != StaffRole.cashier;
}

/// A person who uses the register. The PIN is never stored, only a salted
/// hash. A 4 digit PIN identifies who is at the till; it is not a
/// password for the cloud back office.
class Staff {
  const Staff({
    required this.id,
    required this.name,
    required this.role,
    required this.pinSalt,
    required this.pinHash,
    this.active = true,
  });

  factory Staff.withPin({required String id, required String name, required StaffRole role, required String pin}) {
    final salt = _salt();
    return Staff(id: id, name: name, role: role, pinSalt: salt, pinHash: hashPin(pin, salt));
  }

  final String id;
  final String name;
  final StaffRole role;
  final String pinSalt;
  final String pinHash;
  final bool active;

  bool checkPin(String pin) => hashPin(pin, pinSalt) == pinHash;

  Staff copyWith({String? name, StaffRole? role, String? pin, bool? active}) {
    final salt = pin == null ? pinSalt : _salt();
    return Staff(
      id: id,
      name: name ?? this.name,
      role: role ?? this.role,
      pinSalt: salt,
      pinHash: pin == null ? pinHash : hashPin(pin, salt),
      active: active ?? this.active,
    );
  }

  static String hashPin(String pin, String salt) =>
      sha256.convert(utf8.encode('$salt:$pin')).toString();

  static String _salt() {
    final r = Random.secure();
    return base64UrlEncode(List<int>.generate(12, (_) => r.nextInt(256)));
  }

  static bool validPin(String pin) => RegExp(r'^\d{4}$').hasMatch(pin);
}

/// First-run staff so a new register can be opened. The owner should change
/// the PIN straight away; the login screen says so while it is unchanged.
const defaultOwnerPin = '1234';

/// Every PIN is exactly this many digits, so the pad signs in on the last one.
const pinLength = 4;

/// A new register starts with one owner, who then adds the team.
Staff firstOwner() => Staff.withPin(id: 'staff-owner', name: 'Owner', role: StaffRole.owner, pin: defaultOwnerPin);

List<Staff> demoStaff() => [
      Staff.withPin(id: 'staff-owner', name: 'Owner', role: StaffRole.owner, pin: defaultOwnerPin),
      Staff.withPin(id: 'staff-alex', name: 'Alex', role: StaffRole.manager, pin: '2222'),
      Staff.withPin(id: 'staff-sam', name: 'Sam', role: StaffRole.cashier, pin: '1111'),
    ];
