import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/features/settings/backup_file_selection.dart';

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
  final pending = Completer<PlatformFile?>();
  int singleCalls = 0;
  int multiCalls = 0;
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
  }) {
    singleCalls++;
    return pending.future;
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
    fail('Recovery must not request a multi-selection picker');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File file;
  late _Files picker;
  late FilePickerPlatform original;
  var current = true;

  setUp(() {
    current = true;
    dir = Directory.systemTemp.createTempSync('molstr-picker-unit-');
    // Arbitrary opaque bytes: these tests do not perform cryptography.
    file = File('${dir.path}/opaque.test')..writeAsBytesSync([1, 2, 3, 4]);
    picker = _Files();
    original = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
  });
  tearDown(() {
    FilePickerPlatform.instance = original;
    dir.deleteSync(recursive: true); // Only this test's synthetic directory.
  });

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<List<int>?> select() => pickBackupFile(
      length: 4, title: 'One opaque file', isContextCurrent: () => current);

  Matcher failure(BackupFileSelectionFailure reason) =>
      isA<BackupFileSelectionException>()
          .having((e) => e.failure, 'failure', reason);

  testWidgets('single-file API, bounded local read and foreground completion',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = select();
    expect(picker.singleCalls, 1);
    expect(picker.multiCalls, 0);
    picker.pending.complete(_Picked(file.uri));
    await drain(tester);
    expect(await result, [1, 2, 3, 4]);
  });

  testWidgets('cancellation returns null, not an old success', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = select();
    picker.pending.complete(null);
    await drain(tester);
    expect(await result, isNull);
  });

  testWidgets('wrong-sized file is invalid', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    file.writeAsBytesSync([1]);
    final result = expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.invalidFile)));
    picker.pending.complete(_Picked(file.uri));
    await drain(tester);
    await result;
  });

  testWidgets('missing file is invalid', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    file.deleteSync();
    final result = expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.invalidFile)));
    picker.pending.complete(_Picked(file.uri));
    await drain(tester);
    await result;
  });

  testWidgets('nonlocal URI is rejected without plugin byte reads',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.invalidFile)));
    picker.pending.complete(_Picked(Uri.parse('content://test/opaque')));
    await drain(tester);
    await result;
  });

  testWidgets('cannot open a picker from background', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.interrupted)));
    expect(picker.singleCalls, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('native result before resumed waits without reading file',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = select();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    file.deleteSync();
    picker.pending.complete(_Picked(file.uri));
    var finished = false;
    final observed = result.then((value) {
      finished = true;
      return value;
    });
    await tester.pump();
    expect(finished, isFalse);
    // It must not have attempted to read the nonexistent file while inactive.
    file.writeAsBytesSync([1, 2, 3, 4]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await drain(tester);
    expect(await observed, [1, 2, 3, 4]);
  });

  testWidgets('monotonic paused-to-resumed OS return is supported',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = select();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    picker.pending.complete(_Picked(file.uri));
    await drain(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await drain(tester);
    expect(await result, [1, 2, 3, 4]);
  });

  testWidgets('bounded return deadline rejects still-backgrounded result',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.interrupted)));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    picker.pending.complete(_Picked(file.uri));
    await tester.pump();
    await drain(tester);
    await tester.pump(const Duration(seconds: 2));
    await drain(tester);
    await result;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(picker.singleCalls, 1); // No automatic retry on resume.
  });

  testWidgets('new departure after result fails closed before resume',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.interrupted)));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    picker.pending.complete(_Picked(file.uri));
    await drain(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await drain(tester);
    await result;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('post-resume departure before frame cannot complete selection',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.interrupted)));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    picker.pending.complete(_Picked(file.uri));
    await drain(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await drain(tester);
    await result;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('retired route/context rejects a late picker callback',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final result = expectLater(
        select(), throwsA(failure(BackupFileSelectionFailure.interrupted)));
    current = false;
    picker.pending.complete(_Picked(file.uri));
    await drain(tester);
    await result;
  });
}
