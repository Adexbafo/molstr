import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/navigation/molstr_tab.dart';

void main() {
  group('MolStrTab (navigation single source of truth)', () {
    test('destination order contract', () {
      expect(MolStrTab.all, [
        MolStrTab.home,
        MolStrTab.discover,
        MolStrTab.messages,
        MolStrTab.notifications,
        MolStrTab.profile,
        MolStrTab.wallet,
        MolStrTab.games,
        MolStrTab.settings,
      ]);
      expect(MolStrTab.all.length, 8);
    });

    test('primary six drive the phone bottom bar', () {
      expect(MolStrTab.primary, [
        MolStrTab.home,
        MolStrTab.discover,
        MolStrTab.messages,
        MolStrTab.notifications,
        MolStrTab.wallet,
        MolStrTab.profile,
      ]);
      expect(MolStrTab.primary.length, 6);
      // Secondary destinations stay out of the bottom bar.
      expect(MolStrTab.primary, isNot(contains(MolStrTab.games)));
      expect(MolStrTab.primary, isNot(contains(MolStrTab.settings)));
    });

    test('home is the default destination, settings is last', () {
      expect(MolStrTab.home.index, 0);
      expect(MolStrTab.settings.index, MolStrTab.all.length - 1);
    });

    test('messages sits next to notifications (unread-badge pairing)', () {
      expect(
        (MolStrTab.notifications.index - MolStrTab.messages.index).abs(),
        1,
      );
    });

    test('every tab has a label and an icon', () {
      for (final tab in MolStrTab.all) {
        expect(tab.label, isNotEmpty);
        expect(tab.icon, isNotNull);
      }
    });

    test('labels and icons lists mirror the enum order', () {
      expect(molstrTabLabels.length, MolStrTab.all.length);
      expect(molstrTabIcons.length, MolStrTab.all.length);
      for (var i = 0; i < MolStrTab.all.length; i++) {
        expect(molstrTabLabels[i], MolStrTab.all[i].label);
      }
    });

    test('labels are unique (no duplicate bottom-bar titles)', () {
      expect(molstrTabLabels.toSet().length, molstrTabLabels.length);
    });
  });
}
