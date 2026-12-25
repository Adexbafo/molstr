import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/updates/manual_update_checker.dart';

class InstalledUpdateVersion {
  const InstalledUpdateVersion(this.version, this.build);
  final String version, build;
}

/// No HTTP or package lookup until the user requests and consents to a check.
class ManualUpdateCard extends StatefulWidget {
  const ManualUpdateCard(
      {super.key,
      required this.routing,
      @visibleForTesting this.checker,
      @visibleForTesting this.readInstalled,
      @visibleForTesting this.openRelease});
  final TorProxyService routing;
  final ManualUpdateChecker? checker;
  final Future<InstalledUpdateVersion> Function()? readInstalled;
  final Future<bool> Function(Uri)? openRelease;
  @override
  State<ManualUpdateCard> createState() => _ManualUpdateCardState();
}

class _ManualUpdateCardState extends State<ManualUpdateCard> {
  bool _busy = false;
  UpdateCheckResult? _result;
  String _status =
      'Manual stable-release check. Nothing is downloaded or installed automatically.';
  int _request = 0;
  @override
  void dispose() {
    ++_request;
    super.dispose();
  }

  Future<void> _check() async {
    if (_busy) return;
    final request = ++_request;
    final routing = widget.routing;
    final generation = routing.routingGeneration;
    bool current() => mounted && request == _request;
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final consent = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: const Text('Check published releases?'),
                  content: const Text(
                      'This contacts GitHub using MolStr’s configured routing. The service can observe the request and your outgoing IP. No identity, wallet data or keys are sent. There is no automatic download or installation.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Check now'))
                  ]));
      if (consent != true || !current()) return;
      final installed = await (widget.readInstalled?.call() ??
          (() async {
            final info = await PackageInfo.fromPlatform();
            return InstalledUpdateVersion(info.version, info.buildNumber);
          })());
      if (!current()) return;
      if (!identical(widget.routing, routing) ||
          routing.routingGeneration != generation) {
        throw const UpdateCheckFailure(
            'Routing changed during confirmation. Check again manually.');
      }
      final result =
          await (widget.checker ?? ManualUpdateChecker(routing: routing)).check(
              installedVersion: installed.version,
              installedBuild: installed.build.isEmpty ? null : installed.build);
      if (!current()) return;
      setState(() {
        _result = result;
        final installedLabel =
            '${installed.version}${installed.build.isEmpty ? '' : '+${installed.build}'}';
        _status = switch (result.outcome) {
          UpdateOutcome.noRelease =>
            'No public stable release available yet. Installed: $installedLabel.',
          UpdateOutcome.noNewerRelease =>
            'No newer stable version was advertised. Installed: $installedLabel. Published: ${result.tag}.',
          UpdateOutcome.available =>
            'Published release ${result.tag} is available. Installed: $installedLabel.',
        };
        if (kDebugMode) {
          _status +=
              ' Debug build: this check does not establish signing or upgrade compatibility.';
        }
      });
    } on UpdateCheckFailure catch (error) {
      if (current()) setState(() => _status = error.safeMessage);
    } catch (_) {
      if (current()) {
        setState(() => _status =
            'Installed version or update information could not be read safely. No update was offered.');
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _open() async {
    final result = _result;
    final page = result?.releasePage;
    if (_busy || page == null || result?.outcome != UpdateOutcome.available) {
      return;
    }
    setState(() => _busy = true);
    try {
      final allow = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
                  title: const Text('Open release page in browser?'),
                  content: Text(
                      '$page\n\nThe external browser is outside MolStr’s Tor routing. Verify artifact signatures/checksums and signing compatibility before installing. MolStr will not download or install the update.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Open browser'))
                  ]));
      if (allow != true || !mounted || !identical(_result, result)) return;
      final opened = await (widget.openRelease?.call(page) ??
          launchUrl(page, mode: LaunchMode.externalApplication));
      if (!opened && mounted) {
        setState(() => _status =
            'Release page could not be opened. No update was installed.');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status =
            'Release page could not be opened. No update was installed.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
            leading: const Icon(Icons.system_update_alt),
            title: const Text('Check for updates'),
            subtitle: Text(_status),
            trailing: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : null,
            onTap: _busy ? null : _check),
        if (_result?.outcome == UpdateOutcome.available)
          Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: OutlinedButton(
                  onPressed: _busy ? null : _open,
                  child: const Text('Review release in browser'))),
      ]);
}
