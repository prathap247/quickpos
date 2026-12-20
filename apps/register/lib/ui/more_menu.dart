import 'package:material_ui/material_ui.dart';

import '../services.dart';
import 'manager_approval.dart';
import 'offers_screen.dart';
import 'settlement_screen.dart';
import 'shift_gate.dart';
import 'store_settings_screen.dart';

/// Back-office screens on the till: offers, end of day, store details and
/// printer. Each needs a manager (their own login or a manager PIN).
class MoreMenu extends StatelessWidget {
  const MoreMenu({super.key, required this.services, this.session, required this.onClosed, this.onSellGiftCard});
  final RegisterServices services;
  final RegisterSession? session;
  final VoidCallback onClosed;

  /// Sells or tops up a gift card on the current bill (any cashier).
  final VoidCallback? onSellGiftCard;

  Future<void> _open(BuildContext context, String action, Widget Function(String? approver) screen) async {
    String? approver;
    if (services.staff != null) {
      final s = await approveByManager(context, repo: services.staff!, current: session?.staff, action: action);
      if (s == null) return;
      approver = s.name;
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen(approver)));
    onClosed();
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        key: const Key('more-menu'),
        tooltip: 'More',
        icon: const Icon(Icons.more_vert),
        onSelected: (v) => switch (v) {
          'offers' => _open(context, 'manage offers', (a) => OffersScreen(services: services)),
          'settle' => _open(context, 'settle the day', (a) => SettlementScreen(services: services, staffName: a)),
          'store' => _open(context, 'change store details', (a) => StoreSettingsScreen(services: services)),
          'giftcard' => onSellGiftCard?.call(),
          _ => null,
        },
        itemBuilder: (_) => [
          if (onSellGiftCard != null)
            const PopupMenuItem(
                value: 'giftcard',
                key: Key('menu-giftcard'),
                child: ListTile(leading: Icon(Icons.card_giftcard), title: Text('Sell gift card'))),
          const PopupMenuItem(
              value: 'offers',
              key: Key('menu-offers'),
              child: ListTile(leading: Icon(Icons.local_offer_outlined), title: Text('Offers'))),
          const PopupMenuItem(
              value: 'settle',
              key: Key('menu-settle'),
              child: ListTile(leading: Icon(Icons.point_of_sale), title: Text('End of day'))),
          const PopupMenuItem(
              value: 'store',
              key: Key('menu-store'),
              child: ListTile(leading: Icon(Icons.storefront_outlined), title: Text('Store and printer'))),
        ],
      );
}
