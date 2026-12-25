import 'package:flutter/foundation.dart';

enum AppRuntimeMode { debug, profile, release }

/// Runtime/build-mode identity, not evidence of Git branch, certificate trust,
/// source provenance, or successful data migration.
class AppBuildIdentity {
  const AppBuildIdentity({
    required this.mode,
    required this.isAndroid,
    this.isLinux = false,
  });

  final AppRuntimeMode mode;
  final bool isAndroid;
  final bool isLinux;

  factory AppBuildIdentity.current() => AppBuildIdentity(
      mode: kReleaseMode
          ? AppRuntimeMode.release
          : kProfileMode
              ? AppRuntimeMode.profile
              : AppRuntimeMode.debug,
      isAndroid: !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
      isLinux: !kIsWeb && defaultTargetPlatform == TargetPlatform.linux);

  bool get isAndroidDevelopment => isAndroid && mode != AppRuntimeMode.release;

  bool get isDevelopment =>
      (isAndroid || isLinux) && mode != AppRuntimeMode.release;

  String get modeLabel => switch (mode) {
        AppRuntimeMode.debug => 'Debug',
        AppRuntimeMode.profile => 'Profile',
        AppRuntimeMode.release => 'Release',
      };

  String? get developmentNotice {
    if (!isDevelopment) return null;
    if (isAndroid) {
      return 'Development build — separate local data. Not a public release. '
          'Your existing MolStr installation is not migrated or replaced.';
    }
    return 'Development build — not a public release. Linux builds share this '
        'user’s MolStr data and keyring. The Dev/Profile label does not create '
        'a separate installation or migrate data.';
  }

  /// Keep runtime branding distinct from actual platform-reported metadata.
  /// Neither is proof of certificate trust, source provenance or data isolation.
  String describeInstalledBuild({
    required String version,
    required String buildNumber,
    required String installedAppName,
    required String packageMetadata,
  }) {
    if (version.isEmpty) return 'Version unavailable';
    final versionLine =
        buildNumber.isEmpty ? version : '$version (build $buildNumber)';
    return '$versionLine\n$modeLabel · $displayName\n'
        'Installed app name: $installedAppName\n'
        'Package metadata: $packageMetadata'
        '${isLinux && isDevelopment ? '\n${developmentNotice!}' : ''}';
  }

  String get displayName => !(isAndroid || isLinux)
      ? 'MolStr'
      : switch (mode) {
          AppRuntimeMode.debug => 'MolStr Dev',
          AppRuntimeMode.profile => 'MolStr Profile',
          AppRuntimeMode.release => 'MolStr',
        };

  String get ribbon => switch (mode) {
        AppRuntimeMode.debug => 'DEV',
        AppRuntimeMode.profile => 'PROFILE',
        AppRuntimeMode.release => '',
      };
}
