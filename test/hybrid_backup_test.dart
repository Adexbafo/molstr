import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

void main() {
  test('bundled hybrid native asset self-test and Dart FFI round trip', () {
    expect(probeHybridBackupRuntime(), isTrue);
    final secret = Uint8List.fromList(List.filled(32, 7));
    final backup = createHybridBackup(secret)!;
    expect(backup.envelope.length, hybridBackupLength);
    expect(backup.recoveryKey.length, hybridRecoveryKeyLength);
    final recovered = restoreHybridBackup(backup.envelope, backup.recoveryKey)!;
    expect(recovered, secret);
    recovered.fillRange(0, recovered.length, 0);
    final another = createHybridBackup(secret)!;
    expect(another.envelope, isNot(backup.envelope));
    expect(restoreHybridBackup(backup.envelope, another.recoveryKey), isNull);
    backup.envelope[200] ^= 1;
    expect(restoreHybridBackup(backup.envelope, backup.recoveryKey), isNull);
    backup.dispose();
    another.dispose();
    expect(backup.recoveryKey, everyElement(0));
    secret.fillRange(0, secret.length, 0);
  });
  test('Dart wrapper rejects malformed sizes without entering native code', () {
    expect(createHybridBackup(Uint8List(31)), isNull);
    expect(restoreHybridBackup(Uint8List(1220), Uint8List(103)), isNull);
    expect(restoreHybridBackup(Uint8List(1219), Uint8List(104)), isNull);
  });
}
