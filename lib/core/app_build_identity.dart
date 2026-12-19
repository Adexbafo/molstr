import 'package:flutter/foundation.dart';

enum AppRuntimeMode { debug, profile, release }

/// Runtime/build-mode identity, not evidence of Git branch, certificate trust,
/// source provenance, or successful data migration.
class AppBuildIdentity {
  const AppBuildIdentity({required this.mode, required this.isAndroid});

  final AppRuntimeMode mode;
  final bool isAndroid;

  factory AppBuildIdentity.current() => AppBuildIdentity(
      mode: kReleaseMode
          ? AppRuntimeMode.release
          : kProfileMode
              ? AppRuntimeMode.profile
              : AppRuntimeMode.debug,
      isAndroid: !kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  bool get isAndroidDevelopment => isAndroid && mode != AppRuntimeMode.release;

  String get displayName => !isAndroid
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
