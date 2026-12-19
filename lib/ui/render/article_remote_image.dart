import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/http_url_policy.dart';

/// Article images always require a tap, independently of feed image settings.
/// Uses the bounded routed HTTP client, never an automatic network ImageProvider.
class ArticleRemoteImage extends StatefulWidget {
  const ArticleRemoteImage(
      {super.key, required this.url, this.alt, @visibleForTesting this.fetch});
  final String url;
  final String? alt;
  @visibleForTesting
  final Future<BoundedHttpResponse> Function(Uri uri)? fetch;
  static const maxBytes = 5 * 1024 * 1024;

  @override
  State<ArticleRemoteImage> createState() => _ArticleRemoteImageState();
}

class _ArticleRemoteImageState extends State<ArticleRemoteImage> {
  Uint8List? _bytes;
  bool _busy = false;
  String? _error;
  int _generation = 0;
  TorProxyService? _route;

  @override
  void initState() {
    super.initState();
    _bindRoute();
  }

  void _bindRoute() {
    final route = TorProxyService.activeInstalledService;
    if (identical(route, _route)) return;
    _route?.removeRoutingListener(_routingChanged);
    _route = route;
    _route?.addRoutingListener(_routingChanged);
  }

  void _routingChanged() {
    ++_generation;
    if (mounted) {
      setState(() {
        _bytes = null;
        _busy = false;
        _error = null;
      });
    }
  }

  @override
  void didUpdateWidget(covariant ArticleRemoteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      ++_generation;
      _bytes = null;
      _busy = false;
      _error = null;
    }
  }

  @override
  void dispose() {
    ++_generation;
    _route?.removeRoutingListener(_routingChanged);
    super.dispose();
  }

  String? get _safe => tryNormalizeRemoteHttpsUrl(widget.url,
      allowOnion: TorProxyService.isTorRoutingActive);

  Future<void> _load() async {
    _bindRoute();
    final safe = _safe;
    if (safe == null || _busy) return;
    final generation = ++_generation;
    final route = TorProxyService.activeInstalledService;
    final routeGeneration = route?.routingGeneration;
    bool current() =>
        mounted &&
        generation == _generation &&
        identical(route, TorProxyService.activeInstalledService) &&
        route?.routingGeneration == routeGeneration;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final response = await (widget.fetch?.call(Uri.parse(safe)) ??
          fetchBoundedHttpBytes(Uri.parse(safe),
              maxBytes: ArticleRemoteImage.maxBytes,
              timeout: const Duration(seconds: 30)));
      if (!current()) return;
      final bytes = response.bodyBytes;
      if (response.statusCode != 200 ||
          bytes.length > ArticleRemoteImage.maxBytes ||
          !_raster(bytes)) {
        throw const FormatException('Unsupported article image response.');
      }
      setState(() => _bytes = bytes);
    } catch (_) {
      if (current()) {
        setState(() => _error = 'Image could not load safely. Tap to retry.');
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  // Never hand SVG, HTML, scripts or arbitrary binary data to a rich renderer.
  bool _raster(List<int> b) =>
      (b.length >= 8 &&
          listEquals(b.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10])) ||
      (b.length >= 3 && b[0] == 255 && b[1] == 216 && b[2] == 255) ||
      (b.length >= 6 &&
          (String.fromCharCodes(b.take(6)) == 'GIF87a' ||
              String.fromCharCodes(b.take(6)) == 'GIF89a')) ||
      (b.length >= 12 &&
          String.fromCharCodes(b.take(4)) == 'RIFF' &&
          String.fromCharCodes(b.sublist(8, 12)) == 'WEBP');

  @override
  Widget build(BuildContext context) {
    final safe = _safe;
    if (safe == null) {
      return const Text('[Image unavailable: no secure public image URL]');
    }
    final alt = widget.alt?.trim();
    if (_bytes case final bytes?) {
      return Semantics(
          label: alt == null || alt.isEmpty ? 'Article image' : alt,
          child: Image(
              image: ResizeImage(MemoryImage(bytes),
                  width: 1440, height: 1440, policy: ResizeImagePolicy.fit),
              fit: BoxFit.contain,
              excludeFromSemantics: true,
              errorBuilder: (_, __, ___) =>
                  const Text('Image format could not be decoded.')));
    }
    return OutlinedButton.icon(
        onPressed: _busy ? null : _load,
        icon: const Icon(Icons.image_outlined),
        label: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_busy ? 'Loading article image…' : 'Tap to load image'),
              if (alt != null && alt.isNotEmpty) Text(alt),
              Text(_error ??
                  '${Uri.parse(safe).host} · host can observe your request and IP/routing'),
            ]));
  }
}
