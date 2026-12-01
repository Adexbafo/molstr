import 'package:flutter/foundation.dart';

/// In-memory, per-account unread counters for Notifications and Messages.
/// Resets on app restart.
class UnreadInbox extends ChangeNotifier {
  UnreadInbox._();

  static final UnreadInbox instance = UnreadInbox._();

  final Map<String, int> _notifications = {};
  final Map<String, int> _messages = {};

  /// Index of the currently visible main destination, as defined by
  /// [MolStrTab] (lib/core/navigation/molstr_tab.dart). Pages compare against
  /// their own `MolStrTab.… .index`, never a literal.
  int activeDestination = 0;

  int notifications(String pubkey) => _notifications[pubkey] ?? 0;
  int messages(String pubkey) => _messages[pubkey] ?? 0;

  void incrementNotifications(String pubkey) {
    _notifications[pubkey] = notifications(pubkey) + 1;
    notifyListeners();
  }

  void addMessages(String pubkey, int count) {
    if (count <= 0) {
      return;
    }
    _messages[pubkey] = messages(pubkey) + count;
    notifyListeners();
  }

  void clearNotifications(String pubkey) {
    if ((_notifications[pubkey] ?? 0) == 0) {
      return;
    }
    _notifications[pubkey] = 0;
    notifyListeners();
  }

  void clearMessages(String pubkey) {
    if ((_messages[pubkey] ?? 0) == 0) {
      return;
    }
    _messages[pubkey] = 0;
    notifyListeners();
  }

  void reset() {
    _notifications.clear();
    _messages.clear();
    notifyListeners();
  }
}
