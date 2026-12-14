import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/ui/theme/system_font_resolver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.rizful.molstr/appearance');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('unsupported or missing native font safely falls back', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await SystemFontResolver.loadAndroidSystemFont(), isNull);
    messenger.setMockMethodCallHandler(
        channel, (_) async => throw PlatformException(code: 'unsupported'));
    expect(await SystemFontResolver.loadAndroidSystemFont(), isNull);
  });

  test('rejects collections, web fonts, truncated and oversized buffers', () {
    expect(isSupportedSystemFont(null), isFalse);
    expect(isSupportedSystemFont(Uint8List(4)), isFalse);
    for (final signature in ['ttcf', 'wOFF', 'wOF2']) {
      final bytes = Uint8List(12)..setAll(0, signature.codeUnits);
      expect(isSupportedSystemFont(bytes), isFalse);
    }
    expect(isSupportedSystemFont(Uint8List(8 * 1024 * 1024 + 1)), isFalse);
  });

  test('registers native-selected stand-alone font with content-specific alias',
      () async {
    final bytes =
        File('assets/fonts/inter/Inter-Regular.ttf').readAsBytesSync();
    expect(isSupportedSystemFont(bytes), isTrue);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getSystemFontBytes');
      return bytes;
    });
    final family = await SystemFontResolver.loadAndroidSystemFont();
    expect(family, startsWith('MolStrSystem_'));
    expect(await SystemFontResolver.loadAndroidSystemFont(), family);
  });
}
