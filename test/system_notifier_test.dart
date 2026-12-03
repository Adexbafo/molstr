import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/notifications/system_notifier.dart';

const notificationsTab = 3; // MolStrTab.notifications.index
const messagesTab = 2; // MolStrTab.messages.index

void main() {
  group('decideSystemNotification', () {
    test('notifies on a fresh increase', () {
      final decision = decideSystemNotification(
        notifications: 3,
        messages: 0,
        lastNotifiedNotifications: 0,
        lastNotifiedMessages: 0,
        activeDestinationIndex: 0,
        notificationsTabIndex: notificationsTab,
        messagesTabIndex: messagesTab,
        enabled: true,
      );
      expect(decision, isNotNull);
      expect(decision!.notifications, 3);
      expect(decision.messages, 0);
    });

    test('no change means no notification', () {
      expect(
        decideSystemNotification(
          notifications: 5,
          messages: 2,
          lastNotifiedNotifications: 5,
          lastNotifiedMessages: 2,
          activeDestinationIndex: 0,
          notificationsTabIndex: notificationsTab,
          messagesTabIndex: messagesTab,
          enabled: true,
        ),
        isNull,
      );
    });

    test('decreasing counters never notify', () {
      expect(
        decideSystemNotification(
          notifications: 0,
          messages: 0,
          lastNotifiedNotifications: 4,
          lastNotifiedMessages: 1,
          activeDestinationIndex: 0,
          notificationsTabIndex: notificationsTab,
          messagesTabIndex: messagesTab,
          enabled: true,
        ),
        isNull,
      );
    });

    test('suppresses notifications while their tab is on screen', () {
      final decision = decideSystemNotification(
        notifications: 7,
        messages: 0,
        lastNotifiedNotifications: 0,
        lastNotifiedMessages: 0,
        activeDestinationIndex: notificationsTab,
        notificationsTabIndex: notificationsTab,
        messagesTabIndex: messagesTab,
        enabled: true,
      );
      expect(decision, isNull);
    });

    test('messages still notify while the notifications tab is open', () {
      final decision = decideSystemNotification(
        notifications: 5,
        messages: 2,
        lastNotifiedNotifications: 0,
        lastNotifiedMessages: 0,
        activeDestinationIndex: notificationsTab,
        notificationsTabIndex: notificationsTab,
        messagesTabIndex: messagesTab,
        enabled: true,
      );
      expect(decision, isNotNull);
      expect(decision!.notifications, 0);
      expect(decision.messages, 2);
    });

    test('disabled switch means no notification', () {
      expect(
        decideSystemNotification(
          notifications: 9,
          messages: 9,
          lastNotifiedNotifications: 0,
          lastNotifiedMessages: 0,
          activeDestinationIndex: 0,
          notificationsTabIndex: notificationsTab,
          messagesTabIndex: messagesTab,
          enabled: false,
        ),
        isNull,
      );
    });
  });
}
