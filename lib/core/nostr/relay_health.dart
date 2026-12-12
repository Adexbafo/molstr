import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import 'relay_url_policy.dart';

/// On-demand relay health measurement (Milestone 3 leftover: relay health
/// checks). Probing is always user-initiated — MolStr never connects in the
/// background just to draw a status dot.
class RelayHealth {
  const RelayHealth({
    required this.relay,
    required this.ok,
    this.latencyMs,
    this.error,
  });

  final String relay;
  final bool ok;

  /// Round-trip WebSocket connect time in milliseconds; null on failure.
  final int? latencyMs;

  /// Short failure reason for the UI; null when [ok].
  final String? error;

  /// Sort key: healthy relays first, fastest first, failures last
  /// (alphabetically stable for a tidy list).
  static int compare(RelayHealth a, RelayHealth b) {
    if (a.ok != b.ok) return a.ok ? -1 : 1;
    final aLatency = a.latencyMs ?? 1 << 62;
    final bLatency = b.latencyMs ?? 1 << 62;
    if (aLatency != bLatency) return aLatency.compareTo(bLatency);
    return a.relay.compareTo(b.relay);
  }

  static List<RelayHealth> sorted(Iterable<RelayHealth> results) =>
      results.toList()..sort(compare);
}

class RelayHealthService {
  RelayHealthService({this.connectTimeout = const Duration(seconds: 4)});

  final Duration connectTimeout;

  /// Measures one relay: TCP+TLS+WebSocket handshake time through the
  /// installed proxy route (Tor-aware, like every other connection).
  Future<RelayHealth> measure(String relay) async {
    final targetUrl = tryNormalizeConnectableRelayUrl(
      relay,
      torEnabled: TorProxyService.isTorRoutingActive,
    );
    if (targetUrl == null) {
      final isBlockedOnion =
          isOnionRelayHost(Uri.tryParse(relay.trim())?.host ?? '') &&
              !TorProxyService.isTorRoutingActive;
      return RelayHealth(
        relay: relay,
        ok: false,
        error: isBlockedOnion ? 'Requires Tor' : 'Invalid URL',
      );
    }

    final stopwatch = Stopwatch()..start();
    final torService = TorProxyService.activeInstalledService;
    final initialGen = torService?.routingGeneration;
    var routingChanged = false;
    RoutedWebSocket? routed;
    VoidCallback? routingListener;

    if (torService != null) {
      routingListener = () {
        if (torService.routingGeneration != initialGen) {
          routingChanged = true;
          routed?.abort();
        }
      };
      torService.addRoutingListener(routingListener);
    }

    try {
      routed = TorProxyService.connectInstalledCancellableWebSocket(
        Uri.parse(targetUrl),
      );
      await routed.channel.ready.timeout(connectTimeout);
      if (routingChanged ||
          (torService != null && torService.routingGeneration != initialGen)) {
        throw const SocketException('Routing policy changed.');
      }
      stopwatch.stop();
      return RelayHealth(
        relay: relay,
        ok: true,
        latencyMs: stopwatch.elapsedMilliseconds,
      );
    } on TimeoutException {
      stopwatch.stop();
      return RelayHealth(
        relay: relay,
        ok: false,
        latencyMs: stopwatch.elapsedMilliseconds,
        error: 'Timed out',
      );
    } catch (error) {
      stopwatch.stop();
      return RelayHealth(
        relay: relay,
        ok: false,
        latencyMs: stopwatch.elapsedMilliseconds,
        error: routingChanged ? 'Routing changed' : _shortError(error),
      );
    } finally {
      if (torService != null && routingListener != null) {
        torService.removeRoutingListener(routingListener);
      }
      routed?.abort();
    }
  }

  /// Measures every relay in parallel and returns them sorted
  /// ([RelayHealth.compare]).
  Future<List<RelayHealth>> measureAll(List<String> relays) async {
    final results =
        await Future.wait(relays.map(measure), eagerError: false).catchError(
      (Object _) => const <RelayHealth>[],
    );
    return RelayHealth.sorted(results);
  }

  static String _shortError(Object error) {
    final text = error.toString();
    if (text.contains('Onion addresses require')) return 'Requires Tor';
    if (text.contains('SocketException')) return 'Unreachable';
    if (text.contains('HandshakeException')) return 'TLS failed';
    if (text.contains('WebSocketException')) return 'Not a relay';
    return text.length > 40 ? '${text.substring(0, 37)}…' : text;
  }
}
