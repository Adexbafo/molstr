import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/ui/theme/app_design_tokens.dart';
import 'package:molstr/ui/theme/app_theme.dart';

void main() {
  group('AppDesignTokens registration', () {
    for (final preset in MolStrPreset.values) {
      testWidgets('$preset exposes semantic tokens', (tester) async {
        final theme = MolStrTheme.forPreset(preset);
        final tokens = theme.extension<AppDesignTokens>();
        expect(tokens, isNotNull, reason: '$preset must register tokens');
      });
    }

    testWidgets('nightInk token values match the preset palette',
        (tester) async {
      final theme = MolStrTheme.forPreset(MolStrPreset.nightInk);
      final tokens = theme.extension<AppDesignTokens>()!;
      expect(tokens.surfaceBase, MolStrColors.ink);
      expect(tokens.surfaceCard, MolStrColors.cardDark);
      expect(tokens.accentPrimary, MolStrColors.lightPurple);
    });

    testWidgets('paper is a light theme with a light base surface',
        (tester) async {
      final theme = MolStrTheme.forPreset(MolStrPreset.paper);
      final tokens = theme.extension<AppDesignTokens>()!;
      expect(theme.brightness, Brightness.light);
      expect(tokens.surfaceBase, const Color(0xFFFAF7F2));
      expect(tokens.statusSecure, const Color(0xFF059669));
    });

    testWidgets('high contrast keeps a fully opaque border',
        (tester) async {
      final theme = MolStrTheme.forPreset(MolStrPreset.highContrast);
      final tokens = theme.extension<AppDesignTokens>()!;
      expect(tokens.borderSubtle, Colors.white);
    });

    testWidgets('mono token uses the bundled monospace family',
        (tester) async {
      final theme = MolStrTheme.forPreset(MolStrPreset.orchid);
      final tokens = theme.extension<AppDesignTokens>()!;
      expect(tokens.mono.fontFamily, 'JetBrains Mono');
    });

    testWidgets('context.tokens falls back instead of crashing on a bare theme',
        (tester) async {
      late AppDesignTokens tokens;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: Builder(
            builder: (context) {
              tokens = context.tokens;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(tokens.surfaceBase, isNotNull);
    });
  });

  group('AppDesignTokens value semantics', () {
    test('equality and copyWith', () {
      const a = AppDesignTokens(
        surfaceBase: Colors.black,
        surfaceCard: Colors.black,
        borderSubtle: Colors.white,
        accentPrimary: Colors.white,
        statusSecure: Colors.green,
        statusWarning: Colors.orange,
        textMuted: Colors.grey,
        mono: TextStyle(fontFamily: 'JetBrains Mono', fontSize: 12.5),
      );
      final b = a.copyWith(surfaceCard: Colors.white);
      expect(b.surfaceCard, Colors.white);
      expect(b.surfaceBase, a.surfaceBase);
      expect(b == a, isFalse);
      final c = b.copyWith(surfaceCard: Colors.black);
      expect(c == a, isTrue);
    });

    test('lerp interpolates colors and styles', () {
      const black = AppDesignTokens(
        surfaceBase: Colors.black,
        surfaceCard: Colors.black,
        borderSubtle: Colors.white,
        accentPrimary: Colors.white,
        statusSecure: Colors.green,
        statusWarning: Colors.orange,
        textMuted: Colors.grey,
        mono: TextStyle(fontFamily: 'JetBrains Mono', fontSize: 10),
      );
      const white = AppDesignTokens(
        surfaceBase: Colors.white,
        surfaceCard: Colors.white,
        borderSubtle: Colors.black,
        accentPrimary: Colors.black,
        statusSecure: Colors.green,
        statusWarning: Colors.orange,
        textMuted: Colors.grey,
        mono: TextStyle(fontFamily: 'JetBrains Mono', fontSize: 20),
      );
      final mid = black.lerp(white, 0.5);
      expect(mid.surfaceBase.r, closeTo(0.5, 0.001));
      expect(mid.surfaceBase.g, closeTo(0.5, 0.001));
      expect(mid.mono.fontSize, 15);
    });
  });
}
