import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/http_url_policy.dart';
import '../theme/app_design_tokens.dart';
import 'hashtag_brand_mark.dart';

class NoteText extends StatefulWidget {
  const NoteText({
    super.key,
    required this.content,
    this.style,
    this.loadImages = false,
    this.selectable = true,
  });

  final String content;
  final TextStyle? style;
  final bool loadImages;
  final bool selectable;

  @override
  State<NoteText> createState() => _NoteTextState();
}

class _NoteTextState extends State<NoteText> {
  final List<TapGestureRecognizer> _links = [];
  String? _parsedContent;
  Color? _parsedAccent;
  List<InlineSpan> _spans = const [];
  List<String> _images = const [];
  List<String> _videos = const [];

  @override
  void dispose() {
    for (final link in _links) {
      link.dispose();
    }
    super.dispose();
  }

  Future<void> _openLink(Uri uri) async {
    final safe = tryNormalizeRemoteHttpsUrl(
      uri.toString(),
      allowOnion: TorProxyService.isTorRoutingActive,
    );
    if (safe == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Blocked insecure or private link (only public https:// links open).',
            ),
          ),
        );
      }
      return;
    }
    try {
      final opened = await launchUrl(
        Uri.parse(safe),
        mode: LaunchMode.externalApplication,
      );
      if (!opened && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open this link.')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not open this link.')));
      }
    }
  }

  static final _imagePattern = RegExp(
    r'https?://[^\s]+?\.(?:png|jpe?g|gif|webp)(?:\?[^\s]*)?',
    caseSensitive: false,
  );

  static final _videoPattern = RegExp(
    r'https?://[^\s]+?\.(?:mp4|webm|mov)(?:\?[^\s]*)?',
    caseSensitive: false,
  );

  /// Brand marks for well-known hashtags. They render AFTER the hashtag
  /// text and are shared with the composer chips (day-5 finding #4).
  static Widget? _hashtagIcon(String tag) => hashtagBrandMark(tag);

  // Keep parsing and gesture recognizer allocation out of unrelated rebuilds
  // (for example, incoming engagement counts). This cache is per widget state,
  // never cross-account/global, and includes all inputs used by these spans.
  void _parseIfNeeded(String content, Color accent) {
    if (_parsedContent == content && _parsedAccent == accent) return;
    _parsedContent = content;
    _parsedAccent = accent;
    final tagStyle = TextStyle(color: accent, fontWeight: FontWeight.w700);

    for (final link in _links) {
      link.dispose();
    }
    _links.clear();
    // Match URLs before hashtags so a URL fragment never becomes a tag.
    final pattern =
        RegExp(r'https?://[^\s<>"\x27]+|#[A-Za-z0-9_]+', caseSensitive: false);
    final spans = <InlineSpan>[];
    var last = 0;
    for (final match in pattern.allMatches(content)) {
      if (match.start < last) continue;
      if (match.start > last) {
        spans.add(TextSpan(text: content.substring(last, match.start)));
      }
      final value = match.group(0)!;
      if (!value.startsWith('#')) {
        var end = match.end;
        while (end > match.start && '.,!?;:'.contains(content[end - 1])) {
          end--;
        }
        // Trim a closing parenthesis only when it is not balanced within the URL.
        var url = content.substring(match.start, end);
        while (url.endsWith(')') &&
            ')'.allMatches(url).length > '('.allMatches(url).length) {
          end--;
          url = content.substring(match.start, end);
        }
        final uri = Uri.tryParse(url);
        if (uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty) {
          final recognizer = TapGestureRecognizer()
            ..onTap = () => _openLink(uri);
          _links.add(recognizer);
          spans.add(TextSpan(
              text: url,
              style: TextStyle(
                  color: accent, decoration: TextDecoration.underline),
              recognizer: recognizer));
        } else {
          spans.add(TextSpan(text: url));
        }
        if (end < match.end) {
          spans.add(TextSpan(text: content.substring(end, match.end)));
        }
      } else {
        final icon = _hashtagIcon(value.substring(1).toLowerCase());
        spans.add(TextSpan(text: value, style: tagStyle));
        if (icon != null) {
          spans.add(WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                  padding: const EdgeInsets.only(left: 2), child: icon)));
        }
      }
      last = match.end;
    }
    if (last < content.length) {
      spans.add(TextSpan(text: content.substring(last)));
    }

    _spans = List<InlineSpan>.unmodifiable(spans);
    _images =
        _imagePattern.allMatches(content).map((m) => m.group(0)!).toList();
    _videos =
        _videoPattern.allMatches(content).map((m) => m.group(0)!).toList();
  }

  @override
  Widget build(BuildContext context) {
    final base = widget.style ?? Theme.of(context).textTheme.bodyLarge!;
    _parseIfNeeded(widget.content, Theme.of(context).colorScheme.primary);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        widget.selectable
            ? SelectableText.rich(
                TextSpan(style: base, children: _spans),
                // The surrounding feed/thread owns user scrolling. Preserve
                // text selection without a competing inner drag scrollable.
                scrollPhysics: const NeverScrollableScrollPhysics(),
              )
            : Text.rich(TextSpan(style: base, children: _spans)),
        if (_images.isNotEmpty) const SizedBox(height: 8),
        for (final url in _images) ...[
          _RemoteImage(url: url, autoLoad: widget.loadImages),
          const SizedBox(height: 8),
        ],
        if (_videos.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final url in _videos) ...[
            _VideoTile(url: url),
            const SizedBox(height: 8),
          ],
        ],
      ],
    );
  }
}

/// A remote note image. Loads automatically only when the global
/// "load remote images" setting is on; otherwise it shows a privacy-safe
/// placeholder with a per-image "tap to load" override, so the image host
/// only sees your IP when you actually ask for that picture.
class _RemoteImage extends StatefulWidget {
  const _RemoteImage({required this.url, required this.autoLoad});

  final String url;
  final bool autoLoad;

  @override
  State<_RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends State<_RemoteImage> {
  late bool _revealed = widget.autoLoad;

  String? get _safeUrl => tryNormalizeRemoteHttpsUrl(
        widget.url,
        allowOnion: TorProxyService.isTorRoutingActive,
      );

  void _openExternally() {
    final safe = _safeUrl;
    if (safe == null) return;
    launchUrl(
      Uri.parse(safe),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final safeUrl = _safeUrl;
    if (safeUrl == null) {
      return const SizedBox.shrink();
    }
    final host = Uri.tryParse(safeUrl)?.host ?? '';

    if (_revealed) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.network(
          safeUrl,
          width: double.infinity,
          height: 260,
          fit: BoxFit.cover,
          cacheWidth: 1440,
          errorBuilder: (_, __, ___) => SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _openExternally,
              icon: const Icon(Icons.image_outlined),
              label: const Text('Image could not load — open externally'),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: double.infinity,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => _revealed = true),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tokens.borderSubtle),
            color: tokens.surfaceCard,
          ),
          child: Row(
            children: [
              Icon(
                Icons.image_outlined,
                size: 20,
                color: tokens.textMuted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Tap to load external media',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    if (host.isNotEmpty)
                      Text(
                        'from $host · host sees your IP',
                        style: tokens.mono.copyWith(
                          fontSize: 11,
                          color: tokens.textMuted,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Open externally instead',
                onPressed: _openExternally,
                icon: const Icon(Icons.open_in_new, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VideoTile extends StatelessWidget {
  const _VideoTile({required this.url});

  final String url;

  Future<void> _openVideo(BuildContext context) async {
    final safe = tryNormalizeRemoteHttpsUrl(
      url,
      allowOnion: TorProxyService.isTorRoutingActive,
    );
    if (safe == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Blocked insecure or private video link (only public https:// links open).',
            ),
          ),
        );
      }
      return;
    }
    try {
      final opened = await launchUrl(
        Uri.parse(safe),
        mode: LaunchMode.externalApplication,
      );

      if (!opened && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No application could open this video.'),
          ),
        );
      }
    } catch (_) {
      if (!context.mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open this video.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(url)?.host;

    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: () => _openVideo(context),
        icon: const Icon(Icons.play_circle_outline),
        label: Text(
          host == null || host.isEmpty
              ? 'Open video externally'
              : 'Open video from $host',
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}
