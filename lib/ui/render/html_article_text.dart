import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../../core/nostr/http_url_policy.dart';

/// Converts untrusted HTML to a small, inert Markdown text vocabulary.
/// No browser, CSS, resource loader or HTML-widget renderer is used. The
/// downstream reader gates images behind a tap and confirms links. This is a display
/// projection, not a sanitizer whose output is safe to put in a WebView.
String htmlArticleText(String source, {bool includeImages = false}) {
  const maxInput = 128000;
  const maxNodes = 2048;
  const maxDepth = 24;
  const maxOutput = 192000;
  final fragment = html.parseFragment(
      source.substring(0, source.length > maxInput ? maxInput : source.length));
  final out = StringBuffer();
  var visited = 0;
  var limited = source.length > maxInput;
  var unsafe = false;
  void emit(String text) {
    if (out.length >= maxOutput) {
      limited = true;
      return;
    }
    final remaining = maxOutput - out.length;
    out.write(text.length <= remaining ? text : text.substring(0, remaining));
  }

  String escaped(String text) => text.replaceAllMapped(
      RegExp(r'[\\`*_{}\[\]<>#!|]'), (match) => '\\${match[0]}');
  const removed = {
    'script',
    'style',
    'iframe',
    'object',
    'embed',
    'svg',
    'math',
    'template',
    'noscript',
    'form',
    'input',
    'button',
    'textarea',
    'select',
    'meta',
    'link',
    'base',
    'head',
    'title',
    'canvas',
  };
  const blocks = {
    'article',
    'section',
    'main',
    'header',
    'footer',
    'div',
    'p',
    'aside',
    'figure',
    'figcaption',
    'table',
    'tr',
    'ul',
    'ol'
  };
  String literal(dom.Node node, int depth) {
    if (++visited > maxNodes || depth > maxDepth) {
      limited = true;
      return '';
    }
    if (node is dom.Text) return node.data;
    final text = StringBuffer();
    for (final child in node.nodes) {
      text.write(literal(child, depth + 1));
      if (visited > maxNodes) break;
    }
    return text.toString();
  }

  void visit(dom.Node node, int depth) {
    if (++visited > maxNodes || depth > maxDepth || out.length >= maxOutput) {
      limited = true;
      return;
    }
    if (node is dom.Text) {
      emit(escaped(node.data));
      return;
    }
    if (node is! dom.Element) return;
    final tag = node.localName ?? '';
    if (removed.contains(tag)) {
      unsafe = true;
      return;
    }
    if (node.attributes.keys
        .any((key) => key.toString().toLowerCase().startsWith('on'))) {
      unsafe = true;
    }
    if (tag == 'img') {
      final alt =
          (node.attributes['alt'] ?? '').replaceAll(RegExp(r'\s+'), ' ');
      final src = node.attributes['src'];
      final url = includeImages && src != null
          ? tryNormalizeRemoteHttpsUrl(src, allowOnion: true)
          : null;
      if (url == null) {
        emit(escaped('[Image unavailable${alt.isEmpty ? '' : ': $alt'}]'));
      } else {
        final safe = url
            .replaceAll('<', '%3C')
            .replaceAll('>', '%3E')
            .replaceAll('\\', '%5C');
        emit('![${escaped(alt)}](<$safe>)');
      }
      return;
    }
    if (tag == 'video' || tag == 'audio' || tag == 'source') {
      emit('\n\n[Embedded media not loaded]\n\n');
      return;
    }
    if (tag == 'br') {
      emit('  \n');
      return;
    }
    if (tag == 'hr') {
      emit('\n\n---\n\n');
      return;
    }
    if (tag == 'pre' || tag == 'code') {
      // Indented code cannot terminate a Markdown fence with attacker text.
      final text = literal(node, depth);
      if (tag == 'pre') {
        emit(
            '\n\n${text.split('\n').map((line) => '    $line').join('\n')}\n\n');
      } else {
        // Escaped literal content rather than interpreting markup in code.
        emit(escaped(text));
      }
      return;
    }
    final heading = RegExp(r'^h([1-6])$').firstMatch(tag);
    final block =
        blocks.contains(tag) || heading != null || tag == 'blockquote';
    if (block) emit('\n\n');
    if (heading != null) emit('${'#' * int.parse(heading[1]!)} ');
    if (tag == 'li') emit('\n- ');
    if (tag == 'blockquote') emit('> ');
    if (tag == 'strong' || tag == 'b') emit('**');
    if (tag == 'em' || tag == 'i') emit('*');
    if (tag == 'del' || tag == 's') emit('~~');
    final href = tag == 'a' ? node.attributes['href'] : null;
    final url = href == null
        ? null
        : tryNormalizeRemoteHttpsUrl(href, allowOnion: true);
    if (url != null) emit('[');
    for (final child in node.nodes) {
      visit(child, depth + 1);
      if (visited > maxNodes || out.length >= maxOutput) break;
    }
    if (url != null) {
      final safe = url
          .replaceAll('<', '%3C')
          .replaceAll('>', '%3E')
          .replaceAll('\\', '%5C');
      emit('](<$safe>)');
    }
    if (tag == 'strong' || tag == 'b') emit('**');
    if (tag == 'em' || tag == 'i') emit('*');
    if (tag == 'del' || tag == 's') emit('~~');
    if (tag == 'td' || tag == 'th') emit('   ');
    if (block) emit('\n\n');
  }

  for (final node in fragment.nodes) {
    visit(node, 0);
    if (visited > maxNodes || out.length >= maxOutput) break;
  }
  final text = out.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  return '$text${unsafe ? '\n\n[Some embedded content was omitted for safety.]' : ''}${limited ? '\n\n[HTML text preview limited; inspect article source for the complete original.]' : ''}';
}
