import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr/features/settings/hybrid_restore_page.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

import 'local_identity_restore_test.dart' show RestoreMemoryStorage;

final class _Picked extends PlatformFile {
  _Picked(this.uri);
  @override
  final Uri uri;
  @override
  String get name => uri.pathSegments.last;
  // The production path uses the local URI, never unbounded plugin byte reads.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Files extends FilePickerPlatform {
  final queue = <List<PlatformFile>>[];
  int calls = 0;
  int multiCalls = 0;
  Future<PlatformFile?> Function(int)? onPick;
  Future<void> Function(int)? duringPick;
  @override
  Future<PlatformFile?> pickFile(
      {String? dialogTitle,
      String? initialDirectory,
      FileType type = FileType.any,
      List<String>? allowedExtensions,
      Function(FilePickerStatus)? onFileLoading,
      int compressionQuality = 0,
      AndroidOptions androidOptions = const AndroidOptions(),
      DarwinOptions darwinOptions = const DarwinOptions(),
      WindowsOptions windowsOptions = const WindowsOptions(),
      LinuxOptions linuxOptions = const LinuxOptions(),
      WebOptions webOptions = const WebOptions()}) async {
    calls++;
    if (onPick != null) return onPick!(calls);
    await duringPick?.call(calls);
    return queue.isEmpty ? null : queue.removeAt(0).singleOrNull;
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    multiCalls++;
    final result = await pickFile(dialogTitle: dialogTitle);
    return result == null ? [] : [result];
  }
}

void main() {
  final nsec = Nip19.nsecFromHex('11' * 32);
  late RestoreMemoryStorage storage;
  late IdentityService service;
  late _Files picker;
  late FilePickerPlatform originalPicker;
  late Directory dir;
  late File envelope;
  late File recovery;
  final secret = Uint8List.fromList(List.filled(32, 0x11));

  setUp(() {
    expect(probeHybridBackupRuntime(), isTrue);
    storage = RestoreMemoryStorage();
    service = IdentityService(storage: storage);
    picker = _Files();
    originalPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    dir = Directory.systemTemp.createTempSync('molstr-synthetic-restore-');
    final backup = createHybridBackup(secret)!;
    envelope = File('${dir.path}/fixture.molbak')
      ..writeAsBytesSync(backup.envelope);
    recovery = File('${dir.path}/fixture.molkey')
      ..writeAsBytesSync(backup.recoveryKey);
    backup.dispose();
    picker.queue.addAll([
      [_Picked(envelope.uri)],
      [_Picked(recovery.uri)]
    ]);
  });
  tearDown(() {
    FilePickerPlatform.instance = originalPicker;
    dir.deleteSync(recursive: true); // Synthetic fixture directory only.
  });

  Future<void> mount(WidgetTester tester,
      {Future<void> Function()? onIdentityRestored}) async {
    await tester.pumpWidget(MaterialApp(
        home: HybridRestorePage(
      identityService: service,
      onIdentityRestored: onIdentityRestored,
    )));
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester) async {
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.ensureVisible(find.text('Choose backup files'));
    await tester.tap(find.text('Choose backup files'));
    // File IO is real asynchronous IO; never await it in Flutter's fake time.
    for (var i = 0; i < 150; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
      if (find.byType(AlertDialog).evaluate().isNotEmpty ||
          find.byType(LinearProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> finish(WidgetTester tester, String action) async {
    await tester.tap(find.text(action));
    await tester.pumpAndSettle();
  }

  void background(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  }

  void foreground(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  testWidgets(
      'mount has no file or credential reads and requires acknowledgement',
      (tester) async {
    await mount(tester);
    expect(picker.calls, 0);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
  });

  testWidgets('only public identity review precedes explicit four-field import',
      (tester) async {
    await mount(tester);
    await choose(tester);
    final identity = service.identityFromNsec(nsec);
    expect(find.text(identity.npub), findsOneWidget);
    expect(find.text(nsec), findsNothing);
    expect(find.text('11' * 32), findsNothing);
    expect(storage.writes, isEmpty);
    await finish(tester, 'Restore local identity');
    expect(storage.writes.length, 4);
    expect(picker.multiCalls, 0);
    expect(storage.data['molstr.active.pubkey'], identity.pubkey);
    expect(find.textContaining('Local identity restored.'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets(
      'cancelled review cannot be reused through a queued approval callback',
      (tester) async {
    await mount(tester);
    await choose(tester);
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Restore local identity'))
        .onPressed!;
    await finish(tester, 'Cancel');
    queued();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(storage.writes, isEmpty);
  });

  testWidgets('picker cancellation stops before recovery or storage reads',
      (tester) async {
    picker.queue
      ..clear()
      ..add([]);
    await mount(tester);
    await choose(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
  });

  testWidgets('existing account destination is never overwritten',
      (tester) async {
    storage.data['molstr.accounts.list'] = '["${'a' * 64}"]';
    final before = Map.of(storage.data);
    await mount(tester);
    await choose(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('Nothing was overwritten.'), findsOneWidget);
    expect(storage.data, before);
    expect(storage.writes, isEmpty);
    expect(storage.deletes, isEmpty);
  });

  testWidgets('wrong-sized file stops before credential reads', (tester) async {
    envelope.writeAsBytesSync([0, 1, 2]);
    await mount(tester);
    await choose(tester);
    expect(picker.calls, 1);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('wrong recovery pair cannot reach identity confirmation',
      (tester) async {
    final other = createHybridBackup(secret)!;
    recovery.writeAsBytesSync(other.recoveryKey);
    other.dispose();
    await mount(tester);
    await choose(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
  });

  testWidgets(
      'backgrounding a public review permanently retires queued approval',
      (tester) async {
    await mount(tester);
    await choose(tester);
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Restore local identity'))
        .onPressed!;
    background(tester);
    foreground(tester);
    await tester.pump();
    queued();
    await tester.pump();
    expect(storage.writes, isEmpty);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Restore local identity'))
            .onPressed,
        isNull);
    await finish(tester, 'Cancel');
  });

  testWidgets(
      'explicit OS picker backgrounding is allowed only if foreground returns',
      (tester) async {
    picker.duringPick = (_) async {
      background(tester);
      foreground(tester);
    };
    await mount(tester);
    await choose(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await finish(tester, 'Restore local identity');
    expect(storage.writes.length, 4);
    expect(picker.multiCalls, 0);
  });

  testWidgets('picker result still backgrounded cannot authorize recovery',
      (tester) async {
    picker.duringPick = (_) async {
      background(tester);
    };
    await mount(tester);
    await choose(tester);
    foreground(tester);
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
  });

  testWidgets('credential mutation during picker invalidates the flow',
      (tester) async {
    picker.duringPick = (i) async {
      if (i == 1) await service.switchAccount('a' * 64);
    };
    await mount(tester);
    await choose(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(storage.writes, ['molstr.active.pubkey']);
    expect(
        storage.data.containsKey(
            'molstr.nsec.${service.identityFromNsec(nsec).pubkey}'),
        isFalse);
  });

  testWidgets('partial failure disables retry and never claims restored',
      (tester) async {
    storage.failWrite = 2;
    await mount(tester);
    await choose(tester);
    await finish(tester, 'Restore local identity');
    expect(storage.writes.length, 2);
    expect(storage.deletes, isEmpty);
    expect(find.textContaining('Storage writes may have partially completed.'),
        findsOneWidget);
    expect(find.text('Done'), findsNothing);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Choose backup files'))
            .onPressed,
        isNull);
  });

  testWidgets(
      'periodic dialog rebuilds do not import and cancellation disposes the timer',
      (tester) async {
    await mount(tester);
    await choose(tester);
    // UI uses a real Stopwatch; lifecycle is separately tested above. The timer
    // itself must remain safely disposable after many periodic dialog rebuilds.
    await tester.pump(const Duration(seconds: 121));
    expect(storage.writes, isEmpty);
    await finish(tester, 'Cancel');
    expect(tester.takeException(), isNull);
  });
  testWidgets('second picker cancellation reports no import distinctly',
      (tester) async {
    picker.queue[1] = [];
    await mount(tester);
    await choose(tester);
    expect(
        find.text(
            'Recovery-key selection cancelled. No identity was imported.'),
        findsOneWidget);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
    expect(picker.calls, 2);
    expect(picker.multiCalls, 0);
  });

  testWidgets(
      'invalid recovery file identifies its stage before storage access',
      (tester) async {
    recovery.writeAsBytesSync([1]);
    await mount(tester);
    await choose(tester);
    expect(
        find.text(
            'Invalid or unreadable .molkey file. No identity was imported.'),
        findsOneWidget);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
  });

  testWidgets(
      'delayed OS foreground return still requires explicit public review',
      (tester) async {
    final pending = Completer<PlatformFile?>();
    picker.onPick = (call) async {
      if (call == 1) return pending.future;
      return _Picked(recovery.uri);
    };
    await mount(tester);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.ensureVisible(find.text('Choose backup files'));
    await tester.tap(find.text('Choose backup files'));
    background(tester);
    pending.complete(_Picked(envelope.uri));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
    foreground(tester);
    for (var i = 0;
        i < 150 && find.byType(AlertDialog).evaluate().isEmpty;
        i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Restore this local identity?'), findsOneWidget);
    expect(storage.writes, isEmpty); // Resuming is never approval to write.
    expect(picker.multiCalls, 0);
    await finish(tester, 'Cancel');
    expect(storage.writes, isEmpty);
  });

  testWidgets('disposed restore cannot use a late picker result',
      (tester) async {
    final pending = Completer<PlatformFile?>();
    picker.onPick = (_) => pending.future;
    await mount(tester);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.ensureVisible(find.text('Choose backup files'));
    await tester.tap(find.text('Choose backup files'));
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    pending.complete(_Picked(envelope.uri));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(tester.takeException(), isNull);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
    expect(picker.calls, 1);
  });
  testWidgets('queued choose button cannot run after restore disposal',
      (tester) async {
    await mount(tester);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Choose backup files'))
        .onPressed!;
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    queued();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(picker.calls, 0);
    expect(storage.reads, isEmpty);
    expect(storage.writes, isEmpty);
  });

  testWidgets('completed import notifies once before Done without extra writes',
      (tester) async {
    var notifications = 0;
    List<String>? writesAtNotification;
    await mount(tester, onIdentityRestored: () async {
      notifications++;
      writesAtNotification = List.of(storage.writes);
    });
    await choose(tester);
    expect(notifications, 0);
    expect(storage.writes, isEmpty);
    await finish(tester, 'Restore local identity');
    expect(notifications, 1);
    expect(writesAtNotification?.length, 4);
    expect(storage.writes.length, 4);
    expect(find.text('Done'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Choose backup files'))
            .onPressed,
        isNull);
    await tester.pump();
    expect(notifications, 1);
    expect(storage.writes.length, 4);
    expect(picker.calls, 2);
    expect(storage.deletes, isEmpty);
  });

  testWidgets('Back after saved import does not depend on Done or notify twice',
      (tester) async {
    var notifications = 0;
    bool? routeResult;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return TextButton(
        onPressed: () async {
          routeResult = await Navigator.of(context).push<bool>(
            MaterialPageRoute<bool>(
                builder: (_) => HybridRestorePage(
                      identityService: service,
                      onIdentityRestored: () async {
                        notifications++;
                      },
                    )),
          );
        },
        child: const Text('Open restore'),
      );
    })));
    await tester.tap(find.text('Open restore'));
    await tester.pumpAndSettle();
    await choose(tester);
    await finish(tester, 'Restore local identity');
    expect(notifications, 1);
    expect(storage.writes.length, 4);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Open restore'), findsOneWidget);
    expect(routeResult, isNull);
    expect(notifications, 1);
    expect(storage.writes.length, 4);
    expect((await service.currentIdentity())?.npub,
        service.identityFromNsec(nsec).npub);
  });

  testWidgets(
      'refresh failure preserves imported success and disables reimport',
      (tester) async {
    var notifications = 0;
    await mount(tester, onIdentityRestored: () async {
      notifications++;
      throw StateError('synthetic shell refresh failure');
    });
    await choose(tester);
    await finish(tester, 'Restore local identity');
    expect(notifications, 1);
    expect(storage.writes.length, 4);
    expect(find.textContaining('Local identity restored, but'), findsOneWidget);
    expect(
        find.textContaining('app view could not be refreshed'), findsOneWidget);
    expect(find.textContaining('Do not restore again.'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Choose backup files'))
            .onPressed,
        isNull);
    expect((await service.currentIdentity())?.npub,
        service.identityFromNsec(nsec).npub);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late refresh failure after disposal cannot update dead UI',
      (tester) async {
    final pending = Completer<void>();
    var notifications = 0;
    await mount(tester, onIdentityRestored: () {
      notifications++;
      return pending.future;
    });
    await choose(tester);
    await finish(tester, 'Restore local identity');
    expect(notifications, 1);
    expect(find.text('Done'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    pending.completeError(StateError('synthetic disposed refresh failure'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(storage.writes.length, 4);
    expect(storage.deletes, isEmpty);
  });

  testWidgets('cancelled public review never notifies shell', (tester) async {
    var notifications = 0;
    await mount(tester, onIdentityRestored: () async {
      notifications++;
    });
    await choose(tester);
    expect(notifications, 0);
    await finish(tester, 'Cancel');
    expect(notifications, 0);
    expect(storage.writes, isEmpty);
  });

  testWidgets('cancelled picker never notifies shell', (tester) async {
    picker.queue
      ..clear()
      ..add([]);
    var notifications = 0;
    await mount(tester, onIdentityRestored: () async {
      notifications++;
    });
    await choose(tester);
    expect(notifications, 0);
    expect(storage.writes, isEmpty);
    expect(storage.reads, isEmpty);
  });

  testWidgets('partial credential write never notifies shell', (tester) async {
    storage.failWrite = 2;
    var notifications = 0;
    await mount(tester, onIdentityRestored: () async {
      notifications++;
    });
    await choose(tester);
    await finish(tester, 'Restore local identity');
    expect(notifications, 0);
    expect(storage.writes.length, 2);
    expect(find.textContaining('Storage writes may have partially completed.'),
        findsOneWidget);
    expect(find.text('Done'), findsNothing);
  });

  testWidgets('invalidated review cannot notify through queued approval',
      (tester) async {
    var notifications = 0;
    await mount(tester, onIdentityRestored: () async {
      notifications++;
    });
    await choose(tester);
    final queued = tester
        .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Restore local identity'))
        .onPressed!;
    background(tester);
    foreground(tester);
    await tester.pump();
    queued();
    await tester.pump();
    expect(notifications, 0);
    expect(storage.writes, isEmpty);
    await finish(tester, 'Cancel');
  });

  testWidgets('invalid recovery pair never notifies shell', (tester) async {
    final other = createHybridBackup(secret)!;
    recovery.writeAsBytesSync(other.recoveryKey);
    other.dispose();
    var notifications = 0;
    await mount(tester, onIdentityRestored: () async {
      notifications++;
    });
    await choose(tester);
    expect(notifications, 0);
    expect(storage.writes, isEmpty);
    expect(find.byType(AlertDialog), findsNothing);
  });
}
