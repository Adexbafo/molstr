import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Group E1/E6 enforcement: no secrets or verbose logging in lib/.
///
/// - `print(` and `debugPrint(` are forbidden everywhere except
///   `lib/core/log.dart`, the single kDebugMode-gated entry point.
/// - The literal `nsec1` (an actual key prefix) must never appear in lib/ —
///   key material flows through Nip19 encoding only.
/// - `dart:developer` logging is forbidden (its `log()` bypasses the gate).
void main() {
  final libRoot = Directory('lib');

  final dartFiles = <File>[];
  for (final entity in libRoot.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      dartFiles.add(entity);
    }
  }

  test('lib/ exists and has dart files to scan', () {
    expect(dartFiles, isNotEmpty);
  });

  test('no print/debugPrint outside the log gate (E1/E6)', () {
    final offenders = <String>[];
    for (final file in dartFiles) {
      if (file.path.replaceAll('\\', '/').endsWith('core/log.dart')) {
        continue;
      }
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.contains('debugPrint(') ||
            RegExp(r'\bprint\(').hasMatch(line)) {
          offenders.add('${file.path}:${i + 1}: ${line.trim()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('no dart:developer logging in lib/ (E1)', () {
    final offenders = <String>[];
    for (final file in dartFiles) {
      if (file.readAsStringSync().contains("import 'dart:developer'")) {
        offenders.add(file.path);
      }
    }
    expect(offenders, isEmpty);
  });

  test('no literal key material (nsec1…) anywhere in lib/ (E1)', () {
    final offenders = <String>[];
    for (final file in dartFiles) {
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('nsec1')) {
          offenders.add('${file.path}:${i + 1}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('no hardcoded Lightning/Monero destination outside donate + README', () {
    // Addresses may only appear in the support/donate surfaces, where the
    // user is *sending* money deliberately. Elsewhere a hardcoded address
    // would be a swap-scam risk.
    final allowed = ['features/donate/support_molstr.dart', 'README.md'];
    final offenders = <String>[];
    for (final file in dartFiles) {
      final normalized = file.path.replaceAll('\\', '/');
      if (allowed.any(normalized.contains)) continue;
      final content = file.readAsStringSync();
      if ((content.contains('MolStr@rizful.com') ||
              content.contains('molstrspt@rizful.com')) ||
          RegExp(r'4[0-9A-HJ-NP-Za-km-z]{94}').hasMatch(content)) {
        offenders.add(file.path);
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
