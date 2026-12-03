import 'package:flutter/material.dart';

/// The app's destinations.
///
/// Single source of truth for navigation: the bottom bar, the rail, the
/// IndexedStack, unread badges, the compose FAB, and the unread-inbox pause
/// logic all derive from this enum. Reordering is a change here — never a
/// hunt for magic integers.
///
/// Layout contract (beta redesign, user-approved):
///  * [primary] — the six destinations shown in the phone bottom bar
///    (icons only). Home · Discover · Messages · Notifications · Wallet ·
///    Profile (profile outermost, beta day-2 preference).
///  * [games] and [settings] are secondary: reachable from the top bar
///    (gear icon and the ⋮ menu) and from the desktop rail, not the bottom
///    bar.
enum MolStrTab {
  home,
  discover,
  messages,
  notifications,
  profile,
  wallet,
  games,
  settings;

  /// The destinations that keep a slot in the phone bottom bar.
  static const primary = [
    home,
    discover,
    messages,
    notifications,
    wallet,
    profile,
  ];

  String get label => switch (this) {
        MolStrTab.home => 'Home',
        MolStrTab.discover => 'Discover',
        MolStrTab.messages => 'Messages',
        MolStrTab.notifications => 'Notifications',
        MolStrTab.profile => 'Profile',
        MolStrTab.wallet => 'Wallet',
        MolStrTab.games => 'Games',
        MolStrTab.settings => 'Settings',
      };

  IconData get icon => switch (this) {
        MolStrTab.home => Icons.home_outlined,
        MolStrTab.discover => Icons.explore_outlined,
        MolStrTab.messages => Icons.mail_outline,
        MolStrTab.notifications => Icons.notifications_outlined,
        MolStrTab.profile => Icons.person_outline,
        MolStrTab.wallet => Icons.account_balance_wallet_outlined,
        MolStrTab.games => Icons.sports_esports_outlined,
        MolStrTab.settings => Icons.settings_outlined,
      };

  static const all = MolStrTab.values;
}

/// The ordered labels / icons consumed by the adaptive shell.
final molstrTabLabels = [for (final tab in MolStrTab.all) tab.label];
final molstrTabIcons = [for (final tab in MolStrTab.all) tab.icon];
