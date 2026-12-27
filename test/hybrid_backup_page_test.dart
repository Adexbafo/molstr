import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/features/settings/hybrid_backup_page.dart';
import 'package:molstr/features/settings/hybrid_restore_page.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

class _Identity extends IdentityService {
  _Identity({this.external = false});
  final bool external;
  int reads = 0;
  @override
  Future<Identity?> currentIdentity() async {
    reads++;
    return Identity(
        pubkey: 'a' * 64,
        npub: 'test',
        type: external ? IdentityType.amber : IdentityType.localKey);
  }

  @override
  Future<String?> currentNsecHex() async => external ? null : '1' * 64;
}

final class _Picked extends PlatformFile {
  _Picked(this.uri);
  @override
  final Uri uri;
  @override
  String get name => uri.pathSegments.last;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Files extends FilePickerPlatform {
  final queue = <PlatformFile?>[];
  int calls = 0;
  int multiCalls = 0;
  Future<PlatformFile?> Function(int)? onPick;
  @override
  Future<PlatformFile?> pickFile({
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
    calls++;
    if (onPick != null) return onPick!(calls);
    return queue.isEmpty ? null : queue.removeAt(0);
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

  final saved = <String, Uint8List>{};
  @override
  Future<Uri?> saveFile(
      {required String fileName,
      required Uint8List bytes,
      required String mimeType,
      String? dialogTitle,
      String? initialDirectory,
      Function(FilePickerStatus)? onFileSaving,
      WindowsOptions windowsOptions = const WindowsOptions(),
      LinuxOptions linuxOptions = const LinuxOptions(),
      WebOptions webOptions = const WebOptions()}) async {
    saved[fileName] = Uint8List.fromList(bytes);
    return Uri.file('/test/$fileName');
  }
}

Future<void> create(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(CheckboxListTile));
  await tester.tap(find.byType(CheckboxListTile));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('Create encrypted backup'));
  await tester.tap(find.text('Create encrypted backup'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
      'opening backup performs no key reads; external keys cannot export',
      (tester) async {
    final identity = _Identity(external: true);
    await tester.pumpWidget(
        MaterialApp(home: HybridBackupPage(identityService: identity)));
    await tester.pumpAndSettle();
    expect(identity.reads, 0);
    final createButton = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(createButton.onPressed, isNull);
    await create(tester);
    expect(find.textContaining('Backup unavailable.'), findsOneWidget);
    expect(find.text('Save encrypted backup'), findsNothing);
  });
  testWidgets(
      'exports distinct encrypted/recovery files only with two explicit actions',
      (tester) async {
    final original = FilePickerPlatform.instance;
    final files = _Files();
    FilePickerPlatform.instance = files;
    addTearDown(() => FilePickerPlatform.instance = original);
    await tester.pumpWidget(
        MaterialApp(home: HybridBackupPage(identityService: _Identity())));
    await create(tester);
    expect(files.saved, isEmpty);
    final recoveryButton = tester.widget<OutlinedButton>(find.widgetWithText(
        OutlinedButton, 'Save SECRET recovery key separately'));
    expect(recoveryButton.onPressed, isNull);
    await tester.ensureVisible(find.text('Save encrypted backup'));
    await tester.tap(find.text('Save encrypted backup'));
    await tester.pumpAndSettle();
    expect(files.saved.keys, ['molstr-encrypted-backup.molbak']);
    await tester
        .ensureVisible(find.text('Save SECRET recovery key separately'));
    await tester.tap(find.text('Save SECRET recovery key separately'));
    // Busy progress intentionally continues behind the confirmation modal.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
        find.text('Save the secret recovery key separately'), findsOneWidget);
    expect(files.saved.length, 1);
    await tester.tap(find.text('Choose separate storage'));
    await tester.pumpAndSettle();
    expect(files.saved.length, 2);
    final recovered = restoreHybridBackup(
        files.saved['molstr-encrypted-backup.molbak']!,
        files.saved['molstr-secret-recovery-key.molkey']!);
    expect(recovered, Uint8List.fromList(List.filled(32, 0x11)));
    recovered?.fillRange(0, 32, 0);
    for (final b in files.saved.values) {
      b.fillRange(0, b.length, 0);
    }
  });
  testWidgets('backgrounding discards unexported recovery material',
      (tester) async {
    await tester.pumpWidget(
        MaterialApp(home: HybridBackupPage(identityService: _Identity())));
    await create(tester);
    expect(find.text('Save encrypted backup'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Save encrypted backup'), findsNothing);
    expect(find.textContaining('Backup cleared when'), findsOneWidget);
  });
  group('exported-file recovery UI', () {
    late Directory dir;
    late File envelope;
    late File recovery;
    late _Files picker;
    late FilePickerPlatform original;
    late _Identity identity;

    setUp(() {
      original = FilePickerPlatform.instance;
      picker = _Files();
      FilePickerPlatform.instance = picker;
      identity = _Identity();
      dir = Directory.systemTemp.createTempSync('molstr-recovery-ui-');
      final pair =
          createHybridBackup(Uint8List.fromList(List.filled(32, 0x11)))!;
      envelope = File('${dir.path}/fixture.molbak')
        ..writeAsBytesSync(pair.envelope);
      recovery = File('${dir.path}/fixture.molkey')
        ..writeAsBytesSync(pair.recoveryKey);
      pair.dispose();
    });
    tearDown(() {
      FilePickerPlatform.instance = original;
      dir.deleteSync(recursive: true); // This test's synthetic directory only.
    });

    void enqueuePair() => picker.queue.addAll([
          _Picked(envelope.uri),
          _Picked(recovery.uri),
        ]);

    Future<void> mount(WidgetTester tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
          MaterialApp(home: HybridBackupPage(identityService: identity)));
      await tester.pumpAndSettle();
      expect(identity.reads, 0);
    }

    Future<void> tapTest(WidgetTester tester) async {
      await tester
          .ensureVisible(find.text('Test recovery from exported files'));
      await tester.tap(find.text('Test recovery from exported files'));
      await tester.pump();
    }

    Future<void> drain(WidgetTester tester) async {
      for (var i = 0; i < 150; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 20));
        if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
      }
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }

    testWidgets(
        'two single-file selections yield persistent authentication result',
        (tester) async {
      enqueuePair();
      await mount(tester);
      await tapTest(tester);
      await drain(tester);
      expect(picker.calls, 2);
      expect(picker.multiCalls, 0);
      expect(
          find.text(
              'Recovery authenticated successfully. No key was displayed, imported or sent.'),
          findsOneWidget);
      expect(
          identity.reads, 0); // This test never imports or reads credentials.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.textContaining('Recovery authenticated successfully.'),
          findsOneWidget);
      expect(find.textContaining('Backup cleared when'), findsNothing);
    });

    testWidgets('first-file cancellation replaces an earlier successful result',
        (tester) async {
      enqueuePair();
      await mount(tester);
      await tapTest(tester);
      await drain(tester);
      expect(find.textContaining('Recovery authenticated successfully.'),
          findsOneWidget);
      picker.queue.add(null);
      await tapTest(tester);
      await drain(tester);
      expect(
          find.text(
              'Backup selection cancelled. No recovery test was completed.'),
          findsOneWidget);
      expect(find.textContaining('Recovery authenticated successfully.'),
          findsNothing);
    });

    testWidgets('second-file cancellation has its own feedback',
        (tester) async {
      picker.queue.addAll([_Picked(envelope.uri), null]);
      await mount(tester);
      await tapTest(tester);
      await drain(tester);
      expect(picker.calls, 2);
      expect(picker.multiCalls, 0);
      expect(
          find.text(
              'Recovery-key selection cancelled. No recovery test was completed.'),
          findsOneWidget);
    });

    testWidgets('invalid backup reports the first stage and stops',
        (tester) async {
      envelope.writeAsBytesSync([1]);
      enqueuePair();
      await mount(tester);
      await tapTest(tester);
      await drain(tester);
      expect(picker.calls, 1);
      expect(
          find.text(
              'Invalid or unreadable .molbak file. No recovery test was completed.'),
          findsOneWidget);
    });

    testWidgets('invalid recovery key reports the second stage',
        (tester) async {
      recovery.writeAsBytesSync([1]);
      enqueuePair();
      await mount(tester);
      await tapTest(tester);
      await drain(tester);
      expect(picker.calls, 2);
      expect(picker.multiCalls, 0);
      expect(
          find.text(
              'Invalid or unreadable .molkey file. No recovery test was completed.'),
          findsOneWidget);
    });

    testWidgets(
        'result before resume waits, then requires a fresh second picker',
        (tester) async {
      final second = Completer<PlatformFile?>();
      picker.onPick = (call) async {
        if (call == 1) {
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          return _Picked(envelope.uri);
        }
        return second.future;
      };
      await mount(tester);
      await tapTest(tester);
      expect(picker.calls, 1);
      expect(find.text('Choose the encrypted .molbak file.'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      for (var i = 0; i < 30 && picker.calls < 2; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)));
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(picker.calls, 2);
      expect(picker.multiCalls, 0);
      expect(find.text('Choose the separate SECRET .molkey file.'),
          findsOneWidget);
      second.complete(_Picked(recovery.uri));
      await drain(tester);
      expect(find.textContaining('Recovery authenticated successfully.'),
          findsOneWidget);
    });

    testWidgets(
        'still-backgrounded result times out with explicit interruption',
        (tester) async {
      picker.onPick = (_) async {
        tester.binding
            .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        return _Picked(envelope.uri);
      };
      await mount(tester);
      await tapTest(tester);
      await tester.pump(const Duration(seconds: 2));
      await drain(tester);
      expect(picker.calls, 1);
      expect(find.textContaining('Recovery test interrupted.'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(picker.calls, 1); // No automatic retry.
      expect(find.textContaining('authenticated successfully'), findsNothing);
    });

    testWidgets('disposed page ignores late file-picker completion',
        (tester) async {
      final pending = Completer<PlatformFile?>();
      picker.onPick = (_) => pending.future;
      await mount(tester);
      await tapTest(tester);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      pending.complete(_Picked(envelope.uri));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(tester.takeException(), isNull);
      expect(picker.calls, 1);
      expect(identity.reads, 0);
    });
    testWidgets('queued test button cannot reopen a picker after disposal',
        (tester) async {
      await mount(tester);
      final queued = tester
          .widget<OutlinedButton>(find.widgetWithText(
              OutlinedButton, 'Test recovery from exported files'))
          .onPressed!;
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      queued();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(picker.calls, 0);
    });
  });

  testWidgets('restore callback is forwarded without eager or duplicate events',
      (tester) async {
    final identity = _Identity();
    var notifications = 0;
    Future<void> notify() async {
      notifications++;
    }

    await tester.pumpWidget(MaterialApp(
        home: HybridBackupPage(
      identityService: identity,
      onIdentityRestored: notify,
    )));
    await tester.pumpAndSettle();
    expect(notifications, 0);
    expect(identity.reads, 0);
    await tester.ensureVisible(find.text('Restore encrypted local identity'));
    await tester.tap(find.text('Restore encrypted local identity'));
    await tester.pumpAndSettle();
    final child =
        tester.widget<HybridRestorePage>(find.byType(HybridRestorePage));
    expect(child.identityService, same(identity));
    expect(child.onIdentityRestored, same(notify));
    expect(notifications, 0);
    // Simulate the child's completed-import event; triggering that event is
    // separately exercised by hybrid_restore_page_test with synthetic files.
    await child.onIdentityRestored!();
    expect(notifications, 1);
    Navigator.of(tester.element(find.byType(HybridRestorePage))).pop(true);
    await tester.pumpAndSettle();
    expect(notifications, 1); // Returning via Done must not notify again.
    expect(find.textContaining('Reopen MolStr to load it'), findsNothing);
    expect(find.textContaining('Do not restore again.'), findsOneWidget);
    expect(identity.reads, 0);
  });
}
