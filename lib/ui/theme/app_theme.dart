import 'package:flutter/material.dart';

import 'app_design_tokens.dart';

/// Brand palette (beta redesign #7 — user's starting palette):
/// primary purple #7845D5, accent lavender #B99AFF, base #100B1D,
/// surface #1B142B, primary text #F5F1FC (via onSurface), secondary text
/// #A69AB9.
class MolStrColors {
  static const purple = Color(0xFF7845D5);
  static const deepPurple = Color(0xFF4C1D95);
  static const lightPurple = Color(0xFFB99AFF);
  static const ink = Color(0xFF100B1D);
  static const cardDark = Color(0xFF1B142B);
}

enum MolStrPreset {
  system,
  nightInk,
  plum,
  slate,
  paper,
  highContrast,
  orchid;

  String get label => switch (this) {
        system => 'Follow system',
        nightInk => 'Night Ink',
        plum => 'Plum',
        slate => 'Slate',
        paper => 'Paper',
        highContrast => 'High Contrast',
        orchid => 'Orchid',
      };
}

enum MolStrFont {
  system,
  atkinson,
  jetbrainsMono,
  inter;

  String get label => switch (this) {
        system => 'System default',
        atkinson => 'Atkinson Hyperlegible',
        jetbrainsMono => 'JetBrains Mono',
        inter => 'Inter',
      };

  /// Family name must match the `family:` in pubspec.yaml.
  /// Null means use the operating system's default font.
  String? get family => switch (this) {
        system => null,
        atkinson => 'Atkinson Hyperlegible',
        jetbrainsMono => 'JetBrains Mono',
        inter => 'Inter',
      };
}

class MolStrTheme {
  /// Beta day-2 request: 'Follow system' maps to Night Ink in dark mode and
  /// Paper in light mode. Concrete presets pass through unchanged.
  static MolStrPreset resolvePreset(MolStrPreset preset, Brightness brightness) {
    if (preset != MolStrPreset.system) return preset;
    return brightness == Brightness.dark
        ? MolStrPreset.nightInk
        : MolStrPreset.paper;
  }

  static ThemeData forPreset(
    MolStrPreset preset, [
    MolStrFont font = MolStrFont.system,
  ]) {
    // 'Follow system' resolves against the OS light/dark mode, so every
    // caller (settings previews, tests) gets a concrete theme.
    final resolved = resolvePreset(
      preset,
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
    final brightness =
        preset == MolStrPreset.paper ? Brightness.light : Brightness.dark;

    // Defensive 'system' arms are unreachable in normal flow (resolved
    // above) but keep the switches total for the analyzer.
    final background = switch (resolved) {
      MolStrPreset.system => MolStrColors.ink,
      MolStrPreset.nightInk => MolStrColors.ink,
      MolStrPreset.plum => const Color(0xFF1A0F2E),
      MolStrPreset.slate => const Color(0xFF0F1219),
      MolStrPreset.paper => const Color(0xFFFAF7F2),
      MolStrPreset.highContrast => Colors.black,
      MolStrPreset.orchid => const Color(0xFF261033),
    };

    final surface = switch (resolved) {
      MolStrPreset.system => MolStrColors.cardDark,
      MolStrPreset.nightInk => MolStrColors.cardDark,
      MolStrPreset.plum => const Color(0xFF261645),
      MolStrPreset.slate => const Color(0xFF181D28),
      MolStrPreset.paper => Colors.white,
      MolStrPreset.highContrast => Colors.black,
      MolStrPreset.orchid => const Color(0xFF391B49),
    };

    final accent = switch (resolved) {
      MolStrPreset.system => MolStrColors.lightPurple,
      MolStrPreset.nightInk => MolStrColors.lightPurple,
      MolStrPreset.plum => const Color(0xFFC084FC),
      MolStrPreset.slate => const Color(0xFFA5B4FC),
      MolStrPreset.paper => MolStrColors.deepPurple,
      MolStrPreset.highContrast => Colors.white,
      MolStrPreset.orchid => const Color(0xFFF0ABFC),
    };

    final foreground =
        brightness == Brightness.dark ? Colors.white : const Color(0xFF21172E);

    final scheme = ColorScheme.fromSeed(
      seedColor: MolStrColors.purple,
      brightness: brightness,
    ).copyWith(
      primary: accent,
      onPrimary: brightness == Brightness.dark ? Colors.black : Colors.white,
      surface: surface,
      onSurface: foreground,
      onSurfaceVariant:
          preset == MolStrPreset.highContrast ? Colors.white : null,
      outline: preset == MolStrPreset.highContrast ? Colors.white : null,
    );

    /// Semantic tokens per preset. Every widget reading `context.tokens`
    /// adapts automatically when the user switches themes in Settings.
    final tokens = switch (resolved) {
      MolStrPreset.system => AppDesignTokens(
          surfaceBase: MolStrColors.ink,
          surfaceCard: MolStrColors.cardDark,
          borderSubtle: const Color(0x24FFFFFF),
          accentPrimary: MolStrColors.lightPurple,
          statusSecure: const Color(0xFF34D399),
          statusWarning: const Color(0xFFFBBF24),
          textMuted: const Color(0xFFA69AB9),
        ),
      MolStrPreset.nightInk => AppDesignTokens(
          surfaceBase: MolStrColors.ink,
          surfaceCard: MolStrColors.cardDark,
          borderSubtle: const Color(0x24FFFFFF),
          accentPrimary: MolStrColors.lightPurple,
          statusSecure: const Color(0xFF34D399),
          statusWarning: const Color(0xFFFBBF24),
          textMuted: const Color(0xFFA69AB9),
        ),
      MolStrPreset.paper => AppDesignTokens(
          surfaceBase: const Color(0xFFFAF7F2),
          surfaceCard: Colors.white,
          borderSubtle: const Color(0x1F21172E),
          accentPrimary: MolStrColors.deepPurple,
          statusSecure: const Color(0xFF059669),
          statusWarning: const Color(0xFFB45309),
          textMuted: const Color(0xFF6B6478),
        ),
      MolStrPreset.plum => AppDesignTokens(
          surfaceBase: const Color(0xFF1A0F2E),
          surfaceCard: const Color(0xFF261645),
          borderSubtle: const Color(0x2BFFFFFF),
          accentPrimary: const Color(0xFFC084FC),
          statusSecure: const Color(0xFF34D399),
          statusWarning: const Color(0xFFFBBF24),
          textMuted: const Color(0xFFB8A6D9),
        ),
      MolStrPreset.slate => AppDesignTokens(
          surfaceBase: const Color(0xFF0F1219),
          surfaceCard: const Color(0xFF181D28),
          borderSubtle: const Color(0x24FFFFFF),
          accentPrimary: const Color(0xFFA5B4FC),
          statusSecure: const Color(0xFF34D399),
          statusWarning: const Color(0xFFFBBF24),
          textMuted: const Color(0xFF9AA5B8),
        ),
      MolStrPreset.highContrast => AppDesignTokens(
          surfaceBase: Colors.black,
          surfaceCard: Colors.black,
          borderSubtle: Colors.white,
          accentPrimary: Colors.white,
          statusSecure: const Color(0xFF00E676),
          statusWarning: const Color(0xFFFFD54F),
          textMuted: const Color(0xFFD9D9D9),
        ),
      MolStrPreset.orchid => AppDesignTokens(
          surfaceBase: const Color(0xFF261033),
          surfaceCard: const Color(0xFF391B49),
          borderSubtle: const Color(0x33FFFFFF),
          accentPrimary: const Color(0xFFF0ABFC),
          statusSecure: const Color(0xFF34D399),
          statusWarning: const Color(0xFFFBBF24),
          textMuted: const Color(0xFFC9A9DB),
        ),
    };

    final theme = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: foreground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: surface,
        selectedItemColor: accent,
        unselectedItemColor: scheme.onSurfaceVariant,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: scheme.primaryContainer,
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surface,
        indicatorColor: scheme.primaryContainer,
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: accent,
        foregroundColor: scheme.onPrimary,
      ),
      // Crisp 1px hairlines instead of heavy drop shadows.
      // Component standard (beta redesign #7): card radius 16, input
      // radius 12, screen padding 16, crisp hairlines instead of shadows.
      cardTheme: CardThemeData(
        elevation: 0,
        color: tokens.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: tokens.borderSubtle),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: tokens.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: tokens.accentPrimary, width: 1.5),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tokens.surfaceCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: tokens.borderSubtle),
        ),
      ),
    );

    return theme.copyWith(
      textTheme: theme.textTheme.apply(fontFamily: font.family),
      extensions: [tokens],
    );
  }
}
