import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'bolt11_native.dart';

/// Mutable secrets: caller MUST dispose after exporting. Never log or persist
/// the recovery key with the envelope. Dart/OS copies cannot be reliably erased.
class HybridBackup {
  HybridBackup._(this.envelope, this.recoveryKey);
  final Uint8List envelope;
  final Uint8List recoveryKey;
  void dispose() => recoveryKey.fillRange(0, recoveryKey.length, 0);
}

bool probeHybridBackupRuntime() {
  try {
    return pqSelfTestNative() == 1;
  } catch (_) {
    return false;
  }
}

const hybridBackupLength = 1220;
const hybridRecoveryKeyLength = 104;

HybridBackup? createHybridBackup(Uint8List secret) {
  if (secret.length != 32) return null;
  Pointer<Uint8>? input;
  Pointer<Uint8>? backup;
  Pointer<Uint8>? recovery;
  try {
    input = calloc<Uint8>(32);
    backup = calloc<Uint8>(hybridBackupLength);
    recovery = calloc<Uint8>(hybridRecoveryKeyLength);
    input.asTypedList(32).setAll(0, secret);
    if (createBackupNative(
          input,
          32,
          backup,
          hybridBackupLength,
          recovery,
          hybridRecoveryKeyLength,
        ) !=
        1) {
      return null;
    }
    return HybridBackup._(
      Uint8List.fromList(backup.asTypedList(hybridBackupLength)),
      Uint8List.fromList(recovery.asTypedList(hybridRecoveryKeyLength)),
    );
  } catch (_) {
    return null;
  } finally {
    if (input != null) {
      input.asTypedList(32).fillRange(0, 32, 0);
      calloc.free(input);
    }
    if (backup != null) {
      calloc.free(backup);
    }
    if (recovery != null) {
      recovery
          .asTypedList(hybridRecoveryKeyLength)
          .fillRange(0, hybridRecoveryKeyLength, 0);
      calloc.free(recovery);
    }
  }
}

/// Offline authenticated decryption only: does not import or switch accounts.
/// Caller owns and must wipe the returned plaintext as soon as possible.
Uint8List? restoreHybridBackup(Uint8List envelope, Uint8List recoveryKey) {
  if (envelope.length != hybridBackupLength ||
      recoveryKey.length != hybridRecoveryKeyLength) {
    return null;
  }
  Pointer<Uint8>? backup;
  Pointer<Uint8>? recovery;
  Pointer<Uint8>? output;
  try {
    backup = calloc<Uint8>(hybridBackupLength);
    recovery = calloc<Uint8>(hybridRecoveryKeyLength);
    output = calloc<Uint8>(32);
    backup.asTypedList(hybridBackupLength).setAll(0, envelope);
    recovery.asTypedList(hybridRecoveryKeyLength).setAll(0, recoveryKey);
    if (restoreBackupNative(
          backup,
          hybridBackupLength,
          recovery,
          hybridRecoveryKeyLength,
          output,
          32,
        ) !=
        1) {
      return null;
    }
    return Uint8List.fromList(output.asTypedList(32));
  } catch (_) {
    return null;
  } finally {
    if (backup != null) calloc.free(backup);
    if (recovery != null) {
      recovery
          .asTypedList(hybridRecoveryKeyLength)
          .fillRange(0, hybridRecoveryKeyLength, 0);
      calloc.free(recovery);
    }
    if (output != null) {
      output.asTypedList(32).fillRange(0, 32, 0);
      calloc.free(output);
    }
  }
}
