import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';

enum BackupFileSelectionFailure { invalidFile, interrupted }

class BackupFileSelectionException implements Exception {
  const BackupFileSelectionException(this.failure);
  final BackupFileSelectionFailure failure;
}

/// One explicitly requested file, with bounded local reads only after the app
/// returns to the foreground. This does not decrypt, review or import anything.
Future<Uint8List?> pickBackupFile({
  required int length,
  required String title,
  required bool Function() isContextCurrent,
}) async {
  final session = _PickerReturnSession(isContextCurrent);
  WidgetsBinding.instance.addObserver(session);
  Uint8List? bytes;
  try {
    session.requireForeground();
    // pickFiles() enables multi-selection in the locked Android implementation.
    final picked = await FilePicker.pickFile(dialogTitle: title);
    await session.returnToForeground();
    if (picked == null) return null;
    final path = picked.path;
    if (path == null) {
      throw const BackupFileSelectionException(
          BackupFileSelectionFailure.invalidFile);
    }
    final file = File(path);
    if (await file.length() != length) {
      throw const BackupFileSelectionException(
          BackupFileSelectionFailure.invalidFile);
    }
    session.requireForeground();
    final handle = await file.open();
    try {
      session.requireForeground();
      // Never trust an unbounded plugin byte read or a changing provider size.
      bytes = await handle.read(length + 1);
    } finally {
      await handle.close();
    }
    session.requireForeground();
    if (bytes.length != length) {
      throw const BackupFileSelectionException(
          BackupFileSelectionFailure.invalidFile);
    }
    final result = bytes;
    bytes = null; // The caller now owns and must clear these bytes.
    return result;
  } on FileSystemException {
    throw const BackupFileSelectionException(
        BackupFileSelectionFailure.invalidFile);
  } finally {
    bytes?.fillRange(0, bytes.length, 0);
    session.dispose();
    WidgetsBinding.instance.removeObserver(session);
  }
}

class _PickerReturnSession with WidgetsBindingObserver {
  _PickerReturnSession(this.isContextCurrent)
      : _state =
            WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;

  final bool Function() isContextCurrent;
  AppLifecycleState _state;
  bool _returned = false;
  bool _foregroundSeen = false;
  bool _interrupted = false;
  final _resume = Completer<void>();
  final _stop = Completer<void>();
  Timer? _returnDeadline;

  int _distanceFromForeground(AppLifecycleState state) => switch (state) {
        AppLifecycleState.resumed => 0,
        AppLifecycleState.inactive => 1,
        AppLifecycleState.hidden => 2,
        AppLifecycleState.paused => 3,
        AppLifecycleState.detached => 4,
      };

  void _interrupt() {
    _interrupted = true;
    if (!_resume.isCompleted) _resume.complete();
    if (!_stop.isCompleted) _stop.complete();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final previous = _state;
    _state = state;
    if (!_returned) return; // Only the explicitly opened OS picker is exempt.
    // After its result, allow only a short, monotonic return toward resumed.
    // A new departure, detachment, or post-resume focus loss fails closed.
    if (state == AppLifecycleState.detached ||
        (_foregroundSeen && state != AppLifecycleState.resumed) ||
        (!_foregroundSeen &&
            _distanceFromForeground(state) >
                _distanceFromForeground(previous))) {
      _interrupt();
    } else if (state == AppLifecycleState.resumed) {
      _foregroundSeen = true;
      if (!_resume.isCompleted) _resume.complete();
    }
  }

  Future<void> returnToForeground() async {
    _returned = true;
    _foregroundSeen = _state == AppLifecycleState.resumed;
    // This is a transport handoff, not an extension of any restore review.
    // No file bytes are read while waiting. No approval is inferred on resume.
    _returnDeadline = Timer(const Duration(seconds: 1), _interrupt);
    if (_foregroundSeen && !_resume.isCompleted) _resume.complete();
    await _resume.future;
    requireForeground();
    // Do not immediately launch the next picker on the native-result callback.
    await Future.any<void>([
      WidgetsBinding.instance.endOfFrame,
      _stop.future,
    ]);
    requireForeground();
    _returnDeadline?.cancel();
  }

  void requireForeground() {
    if (_interrupted ||
        !isContextCurrent() ||
        _state != AppLifecycleState.resumed) {
      _interrupt();
      throw const BackupFileSelectionException(
          BackupFileSelectionFailure.interrupted);
    }
  }

  void dispose() {
    _returnDeadline?.cancel();
    _interrupt();
  }
}
