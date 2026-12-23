import 'package:flutter/foundation.dart';

import '../network/tor_proxy_service.dart';
import 'relay_health.dart';

/// One user-driven check shared by the status pane and privacy inspector.
/// Results describe a last check, never continuous connectivity or Tor proof.
/// Context changes retire results; capacity stays held until the old I/O settles.
class RelayHealthSession extends ChangeNotifier {
  RelayHealthSession({
    required this.currentRelays,
    required this.currentRouting,
    RelayHealthService? service,
  }) : _service = service ?? RelayHealthService() {
    refreshContext();
  }

  final List<String> Function() currentRelays;
  final TorProxyService? Function() currentRouting;
  final RelayHealthService _service;
  List<String> _relays = const [];
  TorProxyService? _routing;
  int? _routingGeneration;
  List<RelayHealth>? _results;
  String? _message;
  bool _busy = false;
  bool _disposed = false;
  int _revision = 0;

  bool get busy => _busy;
  int get revision => _revision;
  bool get _current =>
      !_disposed &&
      (_routing == null || _routing!.isInstalled) &&
      listEquals(_relays, currentRelays()) &&
      identical(_routing, currentRouting()) &&
      _routingGeneration == _routing?.routingGeneration;
  List<RelayHealth>? get results => _current ? _results : null;
  String? get message => _current ? _message : null;

  /// Called from the owner's init/didUpdateWidget without notifying during build.
  void refreshContext() {
    if (_disposed) return;
    final routing = currentRouting();
    final relays = currentRelays();
    if (listEquals(_relays, relays) &&
        identical(_routing, routing) &&
        _routingGeneration == routing?.routingGeneration) {
      return;
    }
    if (!identical(_routing, routing)) {
      _routing?.removeRoutingListener(_routeChanged);
      _routing = routing;
      _routing?.addRoutingListener(_routeChanged);
    }
    _relays = List.unmodifiable(relays);
    _routingGeneration = routing?.routingGeneration;
    _retire();
  }

  void _retire() {
    _revision++;
    _results = null;
    _message = null;
  }

  void _routeChanged() {
    if (_disposed) return;
    refreshContext();
    // Do not free _busy: a cancellation is not evidence that I/O has settled.
    notifyListeners();
  }

  Future<List<RelayHealth>?> measure(
      {String? relay, int? expectedRevision}) async {
    if (_disposed || _busy) return null;
    refreshContext();
    if ((expectedRevision != null && expectedRevision != _revision) ||
        !_current ||
        _relays.isEmpty ||
        (relay != null && !_relays.contains(relay))) {
      return null;
    }
    final revision = _revision;
    final requested = relay == null ? List<String>.of(_relays) : [relay];
    _busy = true;
    _message = null;
    notifyListeners();
    try {
      final values = relay == null
          ? await _service.measureAll(requested)
          : [await _service.measure(relay)];
      if (!_current || revision != _revision) return null;
      final keys = values.map((value) => value.relay).toSet();
      if (values.length != requested.length ||
          keys.length != requested.toSet().length ||
          !requested.every(keys.contains)) {
        throw StateError('Incomplete relay-check snapshot');
      }
      final next = <String, RelayHealth>{
        if (relay != null)
          for (final value in _results ?? const <RelayHealth>[])
            value.relay: value,
        for (final value in values) value.relay: value,
      };
      _results = List.unmodifiable(RelayHealth.sorted(next.values));
      return List.unmodifiable(values);
    } catch (_) {
      if (_current && revision == _revision) {
        _message =
            'Relay check unavailable. No new reachability result is shown.';
      }
      return null;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _routing?.removeRoutingListener(_routeChanged);
    _retire();
    super.dispose();
  }
}
