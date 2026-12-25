import 'dart:io';
import '../app_build_identity.dart';
import '../navigation/molstr_tab.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// Decision core (pure, unit-tested): should a system notification fire for
/// the current unread deltas? Returns null when nothing should be shown.
/// Public production API — called from the shell's unread listener.
({bool show, int notifications, int messages})? decideSystemNotification({
  required int notifications,
  required int messages,
  required int lastNotifiedNotifications,
  required int lastNotifiedMessages,
  required int activeDestinationIndex,
  required int notificationsTabIndex,
  required int messagesTabIndex,
  required bool enabled,
}) {
  if (!enabled) return null;
  final deltaN = notifications - lastNotifiedNotifications;
  final deltaM = messages - lastNotifiedMessages;
  if (deltaN <= 0 && deltaM <= 0) return null;
  // Never re-notify for the tab the user is currently looking at: entering
  // the tab already clears the in-app badges.
  final n = activeDestinationIndex == notificationsTabIndex ? 0 : deltaN;
  final m = activeDestinationIndex == messagesTabIndex ? 0 : deltaM;
  if (n <= 0 && m <= 0) return null;
  return (show: true, notifications: n, messages: m);
}

/// Legacy/mixed interaction alerts keep opening Notifications. A message-only
/// alert opens Messages; navigation never starts an external signer load.
String unreadNotificationPayload({
  required int notifications,
  required int messages,
}) =>
    notifications <= 0 && messages > 0
        ? 'molstr:messages'
        : 'molstr:notifications';

MolStrTab? systemNotificationDestination(String? payload) => switch (payload) {
      'molstr:messages' => MolStrTab.messages,
      'molstr:notifications' => MolStrTab.notifications,
      _ => null,
    };

/// OS-level notifications for unread activity (beta day-2 request):
/// Android 8+ notification channel and Linux (freedesktop notifications).
/// Fired only from MolStr's own live relay listeners while the app process
/// is alive — no push service, nothing external involved.
class SystemNotifier {
  SystemNotifier._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static bool _initialized = false;

  /// Runtime flag; persisted by Settings under 'notifications.systemEnabled'.
  static bool enabled = true;

  /// Called when the user taps a MolStr notification in the OS shade.
  /// Wired by main.dart to select the destination named by the payload.
  static void Function(MolStrTab destination)? onNotificationTap;

  static void handleNotificationTap(String? payload) {
    final destination = systemNotificationDestination(payload);
    if (destination != null) onNotificationTap?.call(destination);
  }

  static bool get isSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isLinux);

  static Future<void> ensureInitialized() async {
    if (_initialized || !isSupported) return;
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const linuxInit = LinuxInitializationSettings(
      defaultActionName: 'Open MolStr',
    );
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: androidInit,
          linux: linuxInit,
        ),
        onDidReceiveNotificationResponse: (details) {
          handleNotificationTap(details.payload);
        },
      );
      if (Platform.isAndroid) {
        // Android 13+ requires the runtime permission before any notification
        // is visible; on older versions this resolves immediately.
        await _plugin
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
      }
      _initialized = true;
    } catch (_) {
      // Headless Linux / widget tests may lack a registered platform plugin.
    }
  }

  /// Shows one grouped notification; silently no-ops when unsupported.
  static Future<void> showUnread({
    required int notifications,
    required int messages,
  }) async {
    if (!isSupported || !enabled) return;
    final parts = <String>[
      if (notifications > 0)
        '$notifications new notification${notifications == 1 ? '' : 's'}',
      if (messages > 0) '$messages new message${messages == 1 ? '' : 's'}',
    ];
    if (parts.isEmpty) return;
    await _plugin.show(
      id: 1,
      title: AppBuildIdentity.current().displayName,
      body: parts.join(' · '),
      payload: unreadNotificationPayload(
        notifications: notifications,
        messages: messages,
      ),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'molstr_unread',
          'Unread activity',
          channelDescription: 'New notifications and messages in MolStr',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
        ),
        linux: LinuxNotificationDetails(
          urgency: LinuxNotificationUrgency.normal,
        ),
      ),
    );
  }
}
