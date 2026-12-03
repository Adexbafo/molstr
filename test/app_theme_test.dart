import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/ui/theme/app_theme.dart';

void main() {
  group('MolStrTheme.resolvePreset (Follow system)', () {
    test('system maps to Night Ink in dark mode', () {
      expect(
        MolStrTheme.resolvePreset(MolStrPreset.system, Brightness.dark),
        MolStrPreset.nightInk,
      );
    });

    test('system maps to Paper in light mode', () {
      expect(
        MolStrTheme.resolvePreset(MolStrPreset.system, Brightness.light),
        MolStrPreset.paper,
      );
    });

    test('concrete presets pass through unchanged', () {
      for (final preset in MolStrPreset.values) {
        if (preset == MolStrPreset.system) continue;
        expect(
          MolStrTheme.resolvePreset(preset, Brightness.light),
          preset,
        );
        expect(
          MolStrTheme.resolvePreset(preset, Brightness.dark),
          preset,
        );
      }
    });

    test('labels stay unique across all presets', () {
      final labels =
          MolStrPreset.values.map((p) => p.label).toSet();
      expect(labels.length, MolStrPreset.values.length);
      expect(MolStrPreset.system.label, 'Follow system');
    });
  });
}
