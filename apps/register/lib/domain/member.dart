/// A loyalty member. Members get member prices and member offers.
class Member {
  const Member({required this.id, required this.name, this.phone, this.email, this.cardCode, this.updatedAt, this.active = true});

  final String id;
  final String name;

  /// Looked up at the till by phone number or by scanning the member card.
  final String? phone;
  final String? email;
  final String? cardCode;
  final DateTime? updatedAt;
  final bool active;

  /// Digits only, so "0412 345 678" and "0412345678" match.
  static String digits(String s) => s.replaceAll(RegExp(r'[^0-9]'), '');

  /// Shape of PUT /v1/members (apps/api/src/routes/members.ts).
  Map<String, Object?> toSyncJson() => {
        'id': id,
        'name': name,
        'phone': phone,
        'email': email,
        'cardCode': cardCode,
        'active': active,
      };

  factory Member.fromApi(Map<String, dynamic> j) => Member(
        id: j['id'] as String,
        name: j['name'] as String,
        phone: j['phone'] as String?,
        email: j['email'] as String?,
        cardCode: j['cardCode'] as String?,
        active: j['active'] as bool? ?? true,
        updatedAt: j['updatedAt'] == null ? null : DateTime.parse(j['updatedAt'] as String),
      );
}
