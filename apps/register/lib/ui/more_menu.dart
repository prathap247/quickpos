import 'package:material_ui/material_ui.dart';

import '../data/sale_repository.dart';
import '../services.dart';
import 'account_payment_screen.dart';
import 'checkout_dialogs.dart';
import 'manager_approval.dart';
import 'problems.dart';
import 'sales_report_screen.dart';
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

  /// Opens the cash drawer with no sale. Any cashier can, but the reason is
  /// kept and shows on the owner site.
  Future<void> _openDrawer(BuildContext context) async {
    final reason = await askDrawerReason(context);
    if (reason == null || !context.mounted) return;
    final opened = await services.hardware.tryOpenDrawer();
    try {
      await services.sales.logDrawerOpen(DrawerOpen(
        id: services.newId(),
        registerId: services.registerId,
        reason: reason,
        at: services.clock(),
        staffName: session?.staff.name,
      ));
      services.sync?.nudge();
    } catch (e) {
      if (context.mounted) tellCashier('The drawer opened but the reason was not saved ($e).', context: context);
    }
    if (!opened && context.mounted) tellCashier(drawerProblem, context: context);
    onClosed();
  }

  /// Pay later: find the member, then take what they are paying off.
  Future<void> _account(BuildContext context) async {
    final choice = await showDialog<MemberChoice>(
        context: context, builder: (_) => MemberDialog(repo: services.members, newId: services.newId));
    if (choice is! PickMember || !context.mounted) return onClosed();
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => AccountPaymentScreen(services: services, member: choice.member, session: session)));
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
          'drawer' => _openDrawer(context),
          'account' => _account(context),
          'report' => _open(context, 'see the sales report', (a) => SalesReportScreen(services: services)),
          _ => null,
        },
        itemBuilder: (_) => [
          if (onSellGiftCard != null)
            const PopupMenuItem(
                value: 'giftcard',
                key: Key('menu-giftcard'),
                child: ListTile(leading: Icon(Icons.card_giftcard), title: Text('Sell gift card'))),
          const PopupMenuItem(
              value: 'drawer',
              key: Key('menu-drawer'),
              child: ListTile(leading: Icon(Icons.point_of_sale_outlined), title: Text('Open drawer (no sale)'))),
          if (services.sync != null)
            const PopupMenuItem(
                value: 'account',
                key: Key('menu-account'),
                child: ListTile(leading: Icon(Icons.schedule), title: Text('Pay later account'))),
          const PopupMenuItem(
              value: 'report',
              key: Key('menu-report'),
              child: ListTile(leading: Icon(Icons.bar_chart), title: Text('Sales report'))),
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
