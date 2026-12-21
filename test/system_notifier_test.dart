import 'package:molstr/core/navigation/molstr_tab.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/notifications/system_notifier.dart';

const notificationsTab = 3; // MolStrTab.notifications.index
const messagesTab = 2; // MolStrTab.messages.index

void main() {
  group('OS alert destination', () {
    tearDown(() => SystemNotifier.onNotificationTap = null);

    test('message-only alert opens Messages', () {
      MolStrTab? selected;
      SystemNotifier.onNotificationTap = (tab) => selected = tab;
      final payload = unreadNotificationPayload(notifications: 0, messages: 2);
      SystemNotifier.handleNotificationTap(payload);
      expect(selected, MolStrTab.messages);
    });

    test('interaction and mixed alerts preserve Notifications destination', () {
      for (final messages in [0, 2]) {
        final payload =
            unreadNotificationPayload(notifications: 1, messages: messages);
        expect(systemNotificationDestination(payload), MolStrTab.notifications);
      }
    });

    test('legacy notification payload still works; unknown payload is ignored',
        () {
      final taps = <MolStrTab>[];
      SystemNotifier.onNotificationTap = taps.add;
      SystemNotifier.handleNotificationTap('molstr:notifications');
      SystemNotifier.handleNotificationTap(null);
      SystemNotifier.handleNotificationTap('untrusted:wallet');
      expect(taps, [MolStrTab.notifications]);
    });
  });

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
