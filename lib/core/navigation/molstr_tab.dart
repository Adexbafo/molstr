import 'package:flutter/material.dart';

/// The app's main destinations, in display order.
///
/// Single source of truth for navigation: the bottom bar, the rail, the
/// IndexedStack, unread badges, the compose FAB, and the unread-inbox pause
/// logic all derive from this enum. Reordering the tabs is a change here —
/// never a hunt for magic integers.
enum MolStrTab {
  home,
  messages,
  notifications,
  discover,
  games,
  wallet,
  profile,
  settings;

  String get label => switch (this) {
        MolStrTab.home => 'Home',
        MolStrTab.messages => 'Messages',
        MolStrTab.notifications => 'Notifications',
        MolStrTab.discover => 'Discover',
        MolStrTab.games => 'Games',
        MolStrTab.wallet => 'Wallet',
        MolStrTab.profile => 'Profile',
        MolStrTab.settings => 'Settings',
      };

  IconData get icon => switch (this) {
        MolStrTab.home => Icons.home_outlined,
        MolStrTab.messages => Icons.mail_outline,
        MolStrTab.notifications => Icons.notifications_outlined,
        MolStrTab.discover => Icons.explore_outlined,
        MolStrTab.games => Icons.sports_esports_outlined,
        MolStrTab.wallet => Icons.account_balance_wallet_outlined,
        MolStrTab.profile => Icons.person_outline,
        MolStrTab.settings => Icons.settings_outlined,
      };

  static const all = MolStrTab.values;
}

/// The ordered labels / icons consumed by the adaptive shell.
final molstrTabLabels = [for (final tab in MolStrTab.all) tab.label];
final molstrTabIcons = [for (final tab in MolStrTab.all) tab.icon];
