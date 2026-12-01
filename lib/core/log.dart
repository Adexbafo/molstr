import 'package:flutter/foundation.dart';

/// The only logging entry point allowed in lib/.
///
/// Group E1/E6: nothing in release builds should print to the system log —
/// relay URLs, event counts, and error strings are metadata. [debugLog] is
/// compiled to a no-op in profile and release builds via [kDebugMode].
/// `debugPrint(` and `print(` are forbidden in lib/ (enforced by
/// test/security_secrets_test.dart) except inside this file.
void debugLog(String message) {
  if (kDebugMode) {
    debugPrint(message);
  }
}
