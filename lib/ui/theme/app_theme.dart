import 'package:flutter/foundation.dart';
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

  /// Family name must match the `family:` in pubspec.yaml for bundled fonts.
  /// For [system], prefers the concrete family detected at startup. On
  /// Android API 31+ this can be an actual native-selected font registered
  /// with FontLoader. Generic aliases alone do not guarantee OEM/custom font
  /// inheritance; they remain best-effort fallback on unsupported devices.
  String? get family => switch (this) {
        system => MolStrTheme.systemFontFamilyFor(defaultTargetPlatform),
        atkinson => 'Atkinson Hyperlegible',
        jetbrainsMono => 'JetBrains Mono',
        inter => 'Inter',
      };

  List<String> get fallback => switch (this) {
        system => const ['system-ui', 'sans-serif'],
        jetbrainsMono => const ['monospace', 'sans-serif'],
        _ => const ['sans-serif'],
      };
}

/// User-selectable text scale presets in Settings -> Appearance.
enum MolStrFontScale {
  compact,
  standard,
  large,
  extraLarge;

  String get label => switch (this) {
        compact => 'Small',
        standard => 'Default',
        large => 'Large',
        extraLarge => 'Extra large',
      };

  double get factor => switch (this) {
        compact => 0.92,
        standard => 1.0,
        large => 1.12,
        extraLarge => 1.24,
      };
}

class MolStrTheme {
  /// Optional concrete OS UI font family discovered at startup (e.g. from
  /// GTK `gtk-font-name` / Fontconfig on Linux or OEM system settings on
  /// Android). When null, platform-native system aliases are used.
  static String? detectedSystemFontFamily;

  static String? systemFontFamilyFor(TargetPlatform platform) {
    final detected = detectedSystemFontFamily;
    if (detected != null && detected.isNotEmpty) return detected;
    return switch (platform) {
      TargetPlatform.android => 'sans-serif',
      TargetPlatform.linux => 'system-ui',
      _ => null,
    };
  }

  /// Beta day-2 request: 'Follow system' maps to Night Ink in dark mode and
  /// Paper in light mode. Concrete presets pass through unchanged.
  static MolStrPreset resolvePreset(
      MolStrPreset preset, Brightness brightness) {
    if (preset != MolStrPreset.system) return preset;
    return brightness == Brightness.dark
        ? MolStrPreset.nightInk
        : MolStrPreset.paper;
  }

  static TextTheme _buildTextTheme({
    required Color foreground,
    required Color muted,
    required MolStrFont font,
  }) {
    final isMono = font == MolStrFont.jetbrainsMono;
    final bodyLetterSpacing = isMono ? 0.0 : 0.1;
    final headingLetterSpacing = isMono ? -0.3 : -0.25;
    final family = font.family;
    final fallback = font.fallback;

    TextStyle style({
      required double size,
      required FontWeight weight,
      required double height,
      double letterSpacing = 0.0,
      Color? color,
    }) {
      return TextStyle(
        fontFamily: family,
        fontFamilyFallback: fallback,
        fontSize: size,
        fontWeight: weight,
        height: height,
        letterSpacing: letterSpacing,
        color: color ?? foreground,
      );
    }

    return TextTheme(
      headlineLarge: style(
        size: 30,
        weight: FontWeight.w700,
        height: 1.2,
        letterSpacing: headingLetterSpacing - 0.15,
      ),
      headlineMedium: style(
        size: 25,
        weight: FontWeight.w700,
        height: 1.24,
        letterSpacing: headingLetterSpacing,
      ),
      headlineSmall: style(
        size: 21,
        weight: FontWeight.w700,
        height: 1.26,
        letterSpacing: headingLetterSpacing + 0.05,
      ),
      titleLarge: style(
        size: 18.5,
        weight: FontWeight.w600,
        height: 1.28,
        letterSpacing: -0.1,
      ),
      titleMedium: style(
        size: 16,
        weight: FontWeight.w600,
        height: 1.32,
        letterSpacing: 0.0,
      ),
      titleSmall: style(
        size: 14,
        weight: FontWeight.w600,
        height: 1.34,
        letterSpacing: 0.05,
      ),
      bodyLarge: style(
        size: 15.5,
        weight: FontWeight.w400,
        height: 1.5,
        letterSpacing: bodyLetterSpacing,
      ),
      bodyMedium: style(
        size: 14,
        weight: FontWeight.w400,
        height: 1.45,
        letterSpacing: bodyLetterSpacing,
      ),
      bodySmall: style(
        size: 12.5,
        weight: FontWeight.w400,
        height: 1.4,
        letterSpacing: 0.15,
        color: muted,
      ),
      labelLarge: style(
        size: 14,
        weight: FontWeight.w600,
        height: 1.25,
        letterSpacing: 0.1,
      ),
      labelMedium: style(
        size: 12,
        weight: FontWeight.w600,
        height: 1.25,
        letterSpacing: 0.15,
      ),
      labelSmall: style(
        size: 11,
        weight: FontWeight.w500,
        height: 1.25,
        letterSpacing: 0.2,
      ),
    );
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
        resolved == MolStrPreset.paper ? Brightness.light : Brightness.dark;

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

    final isHighContrast = resolved == MolStrPreset.highContrast;
    final scheme = ColorScheme.fromSeed(
      seedColor: MolStrColors.purple,
      brightness: brightness,
    ).copyWith(
      primary: accent,
      onPrimary: brightness == Brightness.dark ? Colors.black : Colors.white,
      surface: surface,
      onSurface: foreground,
      onSurfaceVariant: isHighContrast ? Colors.white : tokens.textMuted,
      outline: isHighContrast ? Colors.white : tokens.borderSubtle,
      outlineVariant: tokens.borderSubtle,
    );

    final textTheme = _buildTextTheme(
      foreground: foreground,
      muted: tokens.textMuted,
      font: font,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      fontFamily: font.family,
      fontFamilyFallback: font.fallback,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: foreground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleTextStyle: textTheme.titleLarge,
      ),
      dividerTheme: DividerThemeData(
        color: tokens.borderSubtle,
        thickness: 1,
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: surface,
        selectedItemColor: accent,
        unselectedItemColor: scheme.onSurfaceVariant,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: isHighContrast
            ? Colors.white.withValues(alpha: 0.22)
            : accent.withValues(alpha: 0.16),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: selected ? accent : tokens.textMuted,
            size: 22,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: surface,
        indicatorColor: isHighContrast
            ? Colors.white.withValues(alpha: 0.22)
            : accent.withValues(alpha: 0.16),
        selectedIconTheme: IconThemeData(color: accent),
        unselectedIconTheme: IconThemeData(color: tokens.textMuted),
        selectedLabelTextStyle: textTheme.labelMedium?.copyWith(color: accent),
        unselectedLabelTextStyle:
            textTheme.labelMedium?.copyWith(color: tokens.textMuted),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: accent,
        unselectedLabelColor: tokens.textMuted,
        indicatorColor: accent,
        dividerColor: tokens.borderSubtle,
        labelStyle: textTheme.labelLarge,
        unselectedLabelStyle: textTheme.labelLarge,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: accent.withValues(alpha: isHighContrast ? 0.24 : 0.16),
        side: BorderSide(color: tokens.borderSubtle),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        labelStyle: textTheme.labelMedium,
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: accent,
        foregroundColor: scheme.onPrimary,
        elevation: 2,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 42),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 42),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          side: BorderSide(color: tokens.borderSubtle),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      // Crisp 1px hairlines instead of heavy drop shadows.
      // Component standard (beta redesign #7): card radius 16, input
      // radius 12, screen padding 16, crisp hairlines instead of shadows.
      cardTheme: CardThemeData(
        elevation: 0,
        color: tokens.surfaceCard,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(color: tokens.borderSubtle),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(color: tokens.borderSubtle),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide(color: tokens.accentPrimary, width: 1.5),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tokens.surfaceCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(color: tokens.borderSubtle),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: tokens.surfaceCard,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(
            top: Radius.circular(AppRadius.lg),
          ),
          side: BorderSide(color: tokens.borderSubtle),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.all(
          tokens.textMuted.withValues(alpha: 0.4),
        ),
        radius: const Radius.circular(AppRadius.pill),
        thickness: WidgetStateProperty.all(6),
      ),
      extensions: [tokens],
    );
  }
}
