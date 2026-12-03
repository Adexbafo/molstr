import 'package:flutter/material.dart';

/// Unified spacing scale shared across MolStr screens.
class AppSpacing {
  AppSpacing._();

  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;

  /// Bottom clearance for scrollable feeds that sit behind a floating action
  /// button on compact mobile viewports.
  static const double fabScrollClearance = 96;
}

/// Unified corner radius scale.
class AppRadius {
  AppRadius._();

  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double pill = 999;
}

/// Canonical responsive width constraints across phones and desktop windows.
class MolStrWidths {
  MolStrWidths._();

  static const double formMax = 560;
  static const double feedMax = 680;
  static const double profileMax = 760;
}

/// Returns [base] with tabular figures (`tnum`) enabled so numeric counters,
/// timestamps, sats amounts, and relay metrics align cleanly without jitter.
TextStyle tabularStyle(TextStyle? base) {
  final style = base ?? const TextStyle();
  final existing = style.fontFeatures ?? const <FontFeature>[];
  if (existing.contains(FontFeature.tabularFigures())) {
    return style;
  }
  return style.copyWith(
    fontFeatures: [...existing, const FontFeature.tabularFigures()],
  );
}

/// Centers [child] within a bounded reading/form column on wider viewports
/// while staying edge-to-edge on compact mobile screens.
class ResponsiveCenter extends StatelessWidget {
  const ResponsiveCenter({
    super.key,
    required this.child,
    this.maxWidth = MolStrWidths.feedMax,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

/// Semantic design tokens shared by every MolStr surface.
///
/// Registered as a [ThemeExtension] on the root [ThemeData] built by
/// [MolStrTheme.forPreset], so switching the theme preset or font in Settings
/// restyles every widget that reads these tokens — no widget keeps a hardcoded
/// color. Read them with `context.tokens`.
class AppDesignTokens extends ThemeExtension<AppDesignTokens> {
  const AppDesignTokens({
    required this.surfaceBase,
    required this.surfaceCard,
    required this.borderSubtle,
    required this.accentPrimary,
    required this.statusSecure,
    required this.statusWarning,
    required this.textMuted,
    this.mono = const TextStyle(
      fontFamily: 'JetBrains Mono',
      fontSize: 12.5,
      height: 1.4,
      letterSpacing: 0.1,
      fontFeatures: [FontFeature.tabularFigures()],
      fontFamilyFallback: ['monospace'],
    ),
  });

  /// Scaffold / window background.
  final Color surfaceBase;

  /// Card and sheet background.
  final Color surfaceCard;

  /// Crisp 1px hairline used instead of drop shadows.
  final Color borderSubtle;

  /// Brand accent (buttons, highlights, active states).
  final Color accentPrimary;

  /// "Routing protected" indicator (Tor active, signature verified).
  final Color statusSecure;

  /// "Attention" indicator (proxy off, external media pending).
  final Color statusWarning;

  /// Secondary text: timestamps, provenance, hints.
  final Color textMuted;

  /// Monospace style for cryptographic identifiers: npub1…, note1…,
  /// NIP-05 addresses, relay wss:// URLs, satoshi amounts.
  final TextStyle mono;

  static const _fallback = AppDesignTokens(
    surfaceBase: Color(0xFF100B1D),
    surfaceCard: Color(0xFF1B142B),
    borderSubtle: Color(0x1FFFFFFF),
    accentPrimary: Color(0xFFB99AFF),
    statusSecure: Color(0xFF34D399),
    statusWarning: Color(0xFFFBBF24),
    textMuted: Color(0xFFA69AB9),
    mono: TextStyle(
      fontFamily: 'JetBrains Mono',
      fontSize: 12.5,
      height: 1.35,
    ),
  );

  @override
  AppDesignTokens copyWith({
    Color? surfaceBase,
    Color? surfaceCard,
    Color? borderSubtle,
    Color? accentPrimary,
    Color? statusSecure,
    Color? statusWarning,
    Color? textMuted,
    TextStyle? mono,
  }) {
    return AppDesignTokens(
      surfaceBase: surfaceBase ?? this.surfaceBase,
      surfaceCard: surfaceCard ?? this.surfaceCard,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      accentPrimary: accentPrimary ?? this.accentPrimary,
      statusSecure: statusSecure ?? this.statusSecure,
      statusWarning: statusWarning ?? this.statusWarning,
      textMuted: textMuted ?? this.textMuted,
      mono: mono ?? this.mono,
    );
  }

  @override
  AppDesignTokens lerp(AppDesignTokens? other, double t) {
    if (other == null) return this;
    return AppDesignTokens(
      surfaceBase: Color.lerp(surfaceBase, other.surfaceBase, t)!,
      surfaceCard: Color.lerp(surfaceCard, other.surfaceCard, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      accentPrimary: Color.lerp(accentPrimary, other.accentPrimary, t)!,
      statusSecure: Color.lerp(statusSecure, other.statusSecure, t)!,
      statusWarning: Color.lerp(statusWarning, other.statusWarning, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      mono: TextStyle.lerp(mono, other.mono, t)!,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppDesignTokens &&
      other.surfaceBase == surfaceBase &&
      other.surfaceCard == surfaceCard &&
      other.borderSubtle == borderSubtle &&
      other.accentPrimary == accentPrimary &&
      other.statusSecure == statusSecure &&
      other.statusWarning == statusWarning &&
      other.textMuted == textMuted &&
      other.mono == mono;

  @override
  int get hashCode => Object.hash(
        surfaceBase,
        surfaceCard,
        borderSubtle,
        accentPrimary,
        statusSecure,
        statusWarning,
        textMuted,
        mono,
      );

  /// Used when a widget tree has no MolStr theme (e.g. bare widget tests).
  static AppDesignTokens of(ThemeData theme) =>
      theme.extension<AppDesignTokens>() ?? _fallback;
}

extension AppDesignTokensContext on BuildContext {
  /// Semantic MolStr design tokens for the current theme.
  AppDesignTokens get tokens => AppDesignTokens.of(Theme.of(this));
}

/// Fixed brand-identity values that intentionally do NOT follow the theme
/// presets: the violet banner and the Follow-system swatch are MolStr's
/// identity, the same on every surface and in every theme.
class MolStrBrand {
  MolStrBrand._();

  /// Top color of the profile banner gradient.
  static const Color bannerTop = Color(0xFF7C3AED);

  /// Bottom color of the profile banner gradient.
  static const Color bannerBottom = Color(0xFF4C1D95);

  /// Light half of the 'Follow system' swatch (represents light mode).
  static const Color swatchLight = Color(0xFFB99AFF);

  /// The profile banner gradient (top -> bottom violet).
  static const LinearGradient bannerGradient = LinearGradient(
    colors: [bannerTop, bannerBottom],
  );
}
