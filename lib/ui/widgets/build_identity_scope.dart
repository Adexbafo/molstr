import 'package:flutter/material.dart';
import '../../core/app_build_identity.dart';

/// Covers the Navigator, including pushed routes and dialogs. Isolated widgets
/// without this root scope keep the neutral product name, not a release claim.
class BuildIdentityScope extends InheritedWidget {
  const BuildIdentityScope(
      {super.key, required this.identity, required super.child});
  final AppBuildIdentity identity;

  static AppBuildIdentity? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<BuildIdentityScope>()
      ?.identity;

  static String nameOf(BuildContext context) =>
      maybeOf(context)?.displayName ?? 'MolStr';

  static AppBuildIdentity? identityOf(BuildContext context) => maybeOf(context);

  @override
  bool updateShouldNotify(BuildIdentityScope oldWidget) =>
      identity.mode != oldWidget.identity.mode ||
      identity.isAndroid != oldWidget.identity.isAndroid ||
      identity.isLinux != oldWidget.identity.isLinux;
}

class BuildIdentityFrame extends StatelessWidget {
  const BuildIdentityFrame(
      {super.key, required this.identity, required this.child});
  final AppBuildIdentity identity;
  final Widget child;

  @override
  Widget build(BuildContext context) => BuildIdentityScope(
        identity: identity,
        child: identity.isDevelopment
            ? Banner(
                message: identity.ribbon,
                location: BannerLocation.topEnd,
                color: const Color(0xff6424a8),
                textStyle: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
                child: child,
              )
            : child,
      );
}
