import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../network/tor_proxy_service.dart';
import '../nostr/http_url_policy.dart';
import '../nostr/safe_json.dart';

/// Strict numeric stable-release versions. Build metadata is compared only when
/// both builds are numeric; absent metadata never authorizes a same-version downgrade.
class AppReleaseVersion implements Comparable<AppReleaseVersion> {
  AppReleaseVersion._(this.major, this.minor, this.patch, this.build);
  final int major, minor, patch;
  final int? build;
  static AppReleaseVersion parse(String value, {String? installedBuild}) {
    final match = RegExp(
            r'^v?(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})(?:\+(0|[1-9][0-9]{0,8}))?$')
        .firstMatch(value);
    if (match == null) throw const FormatException('Unsupported version.');
    final build = match[4] ?? installedBuild;
    if (build != null && !RegExp(r'^(0|[1-9][0-9]{0,8})$').hasMatch(build)) {
      throw const FormatException('Unsupported build number.');
    }
    return AppReleaseVersion._(int.parse(match[1]!), int.parse(match[2]!),
        int.parse(match[3]!), build == null ? null : int.parse(build));
  }

  @override
  int compareTo(AppReleaseVersion other) {
    for (final pair in [
      (major, other.major),
      (minor, other.minor),
      (patch, other.patch)
    ]) {
      final compared = pair.$1.compareTo(pair.$2);
      if (compared != 0) return compared;
    }
    return build != null && other.build != null
        ? build!.compareTo(other.build!)
        : 0;
  }
}

enum UpdateOutcome { noRelease, noNewerRelease, available }

class UpdateCheckResult {
  const UpdateCheckResult(this.outcome, {this.tag, this.releasePage});
  final UpdateOutcome outcome;
  final String? tag;
  final Uri? releasePage;
}

class UpdateCheckFailure implements Exception {
  const UpdateCheckFailure(this.safeMessage);
  final String safeMessage;
  @override
  String toString() => safeMessage;
}

class ManualUpdateChecker {
  ManualUpdateChecker({required this.routing, this.fetch});
  final TorProxyService routing;
  // Test transport only; production always uses the bounded routed HTTP client.
  final Future<BoundedHttpResponse> Function(Uri)? fetch;
  static final endpoint =
      Uri.parse('https://api.github.com/repos/Adexbafo/molstr/releases/latest');
  static const maxBytes = 128 * 1024;

  Future<UpdateCheckResult> check(
      {required String installedVersion, String? installedBuild}) async {
    AppReleaseVersion installed;
    try {
      installed = AppReleaseVersion.parse(installedVersion,
          installedBuild: installedBuild);
    } catch (_) {
      throw const UpdateCheckFailure(
          'Installed version could not be compared safely. No update was offered.');
    }
    final generation = routing.routingGeneration;
    void guard() {
      if (!identical(TorProxyService.activeInstalledService, routing) ||
          routing.routingGeneration != generation ||
          (routing.config.enabled && !routing.isSupported)) {
        throw const UpdateCheckFailure(
            'Routing changed or is unavailable. No fallback connection was attempted.');
      }
    }

    guard();
    try {
      final response = await (fetch?.call(endpoint) ??
          fetchBoundedHttpBytes(endpoint,
              headers: {
                'Accept': 'application/vnd.github+json',
                'User-Agent': 'MolStr-update-check'
              },
              maxBytes: maxBytes,
              timeout: const Duration(seconds: 15)));
      guard();
      return interpret(response, installed);
    } on UpdateCheckFailure {
      rethrow;
    } on TimeoutException {
      throw const UpdateCheckFailure(
          'Update check timed out. Try again manually later.');
    } on HandshakeException {
      throw const UpdateCheckFailure(
          'TLS verification/negotiation failed. Certificate checks were not bypassed.');
    } on SocketException {
      throw const UpdateCheckFailure(
          'Could not connect using the configured route. No browser fallback was attempted.');
    } catch (_) {
      throw const UpdateCheckFailure(
          'Update information could not be validated. No update was offered.');
    }
  }

  static UpdateCheckResult interpret(
      BoundedHttpResponse response, AppReleaseVersion installed) {
    if (response.bodyBytes.length > maxBytes) {
      throw const UpdateCheckFailure(
          'Update response exceeded the size limit.');
    }
    if (response.statusCode == 404) {
      return const UpdateCheckResult(UpdateOutcome.noRelease);
    }
    if (response.statusCode == 403 || response.statusCode == 429) {
      throw const UpdateCheckFailure(
          'The release service denied or rate-limited this check. Try again manually later.');
    }
    if (response.statusCode != 200) {
      throw const UpdateCheckFailure(
          'The release service did not return usable update information.');
    }
    try {
      final json =
          safeJsonDecode(utf8.decode(response.bodyBytes), maxLength: maxBytes);
      if (json is! Map ||
          json['draft'] != false ||
          json['prerelease'] != false ||
          json['tag_name'] is! String ||
          json['published_at'] is! String ||
          DateTime.tryParse(json['published_at'] as String) == null) {
        throw const FormatException('Invalid published release.');
      }
      final tag = json['tag_name'] as String;
      final latest = AppReleaseVersion.parse(tag);
      final page = Uri.parse(
          'https://github.com/Adexbafo/molstr/releases/tag/${Uri.encodeComponent(tag)}');
      // Use only the fixed repository page; never launch arbitrary asset URLs,
      // release-body links, redirects, foreign repositories or query strings.
      final rawPage = json['html_url'];
      if (rawPage is! String) {
        throw const FormatException('Missing release page.');
      }
      final supplied = Uri.parse(rawPage);
      final segments = supplied.pathSegments;
      if (supplied.scheme != 'https' ||
          supplied.host != 'github.com' ||
          supplied.userInfo.isNotEmpty ||
          supplied.hasPort ||
          supplied.hasQuery ||
          supplied.hasFragment ||
          segments.length != 5 ||
          segments[0] != 'Adexbafo' ||
          segments[1] != 'molstr' ||
          segments[2] != 'releases' ||
          segments[3] != 'tag' ||
          segments[4] != tag) {
        throw const FormatException('Unexpected release page.');
      }
      return UpdateCheckResult(
          latest.compareTo(installed) > 0
              ? UpdateOutcome.available
              : UpdateOutcome.noNewerRelease,
          tag: tag,
          releasePage: page);
    } catch (_) {
      throw const UpdateCheckFailure(
          'Published release metadata was invalid or unsupported. No update was offered.');
    }
  }
}
