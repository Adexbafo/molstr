import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const MethodChannel _appearanceChannel =
    MethodChannel('com.rizful.molstr/appearance');

final RegExp _trailingSizePattern =
    RegExp(r'\s+(?:\d+(?:\.\d+)?(?:pt|px)?)\s*$', caseSensitive: false);
final RegExp _trailingStylePattern = RegExp(
  r'\s+(?:Regular|Medium|Bold|Light|Thin|Semibold|SemiBold|Book|Roman|Normal|Italic|Oblique)\s*$',
  caseSensitive: false,
);
final RegExp _safeFamilyPattern = RegExp(r"^[A-Za-z0-9 _.,+'()-]{1,80}$");

/// Strips GTK/Pango size and style suffixes (e.g. `"Cantarell Regular 11"` ->
/// `"Cantarell"`, `"Ubuntu Sans, 10"` -> `"Ubuntu Sans"`).
@visibleForTesting
String? parseDesktopFontDescription(String? raw) {
  if (raw == null) return null;
  var value = raw.trim();
  if (value.isEmpty) return null;
  if ((value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))) {
    value = value.substring(1, value.length - 1).trim();
  }
  // Pango descriptions sometimes separate size with a comma (`"Noto Sans, 10"`).
  final commaIndex = value.lastIndexOf(',');
  if (commaIndex > 0) {
    final after = value.substring(commaIndex + 1).trim();
    if (RegExp(r'^\d+(?:\.\d+)?$').hasMatch(after)) {
      value = value.substring(0, commaIndex).trim();
    } else {
      // Fontconfig family lists (`"Ubuntu Sans,Noto Sans"`): keep primary family.
      value = value.split(',').first.trim();
    }
  }
  value = value.replaceFirst(_trailingSizePattern, '').trim();
  while (_trailingStylePattern.hasMatch(value)) {
    value = value.replaceFirst(_trailingStylePattern, '').trim();
  }
  if (value.isEmpty || !_safeFamilyPattern.hasMatch(value)) return null;
  return value;
}

@visibleForTesting
String? parseGtkSettingsIniFont(String iniContents) {
  for (final rawLine in iniContents.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) continue;
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim();
    if (key == 'gtk-font-name') {
      return parseDesktopFontDescription(line.substring(eq + 1));
    }
  }
  return null;
}

/// Resolves the active OS UI font family for `MolStrFont.system` on Android
/// and Linux so "System default" inherits the device's configured typeface
/// instead of bundled Inter or hardcoded Roboto.
class SystemFontResolver {
  SystemFontResolver._();

  static Future<String?> detect() async {
    if (kIsWeb) return null;

    // 1. Query native platform channel first (GTK GtkSettings on Linux,
    //    OEM/system configuration on Android).
    if (Platform.isAndroid || Platform.isLinux) {
      try {
        final raw =
            await _appearanceChannel.invokeMethod<String>('getSystemFontFamily');
        final parsed = parseDesktopFontDescription(raw);
        if (parsed != null) return parsed;
      } catch (_) {
        // Fall through to synchronous GTK settings.ini / OS alias fallback.
      }
    }

    // 2. On Linux desktops, inspect GTK4/GTK3 settings.ini synchronously.
    if (Platform.isLinux) {
      final home = Platform.environment['HOME'];
      final xdgConfig = Platform.environment['XDG_CONFIG_HOME'] ??
          (home != null && home.isNotEmpty ? '$home/.config' : null);
      if (xdgConfig != null) {
        for (final rel in const [
          'gtk-4.0/settings.ini',
          'gtk-3.0/settings.ini',
        ]) {
          try {
            final file = File('$xdgConfig/$rel');
            if (file.existsSync()) {
              final parsed = parseGtkSettingsIniFont(file.readAsStringSync());
              if (parsed != null) return parsed;
            }
          } catch (_) {}
        }
      }
    }

    return null;
  }
}
