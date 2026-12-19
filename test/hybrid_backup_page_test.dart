import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/features/settings/hybrid_backup_page.dart';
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

class _Files extends FilePickerPlatform {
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
}
