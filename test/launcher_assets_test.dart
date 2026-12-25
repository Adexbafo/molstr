import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'Android retains branded density assets and adds round/themed references',
      () {
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains(r'android:label="${appLabel}"'));
    expect(manifest, contains('android:roundIcon="@mipmap/ic_launcher"'));
    for (final entry in {
      'mdpi': 48,
      'hdpi': 72,
      'xhdpi': 96,
      'xxhdpi': 144,
      'xxxhdpi': 192
    }.entries) {
      final png =
          File('android/app/src/main/res/mipmap-${entry.key}/ic_launcher.png')
              .readAsBytesSync();
      final dimensions = ByteData.sublistView(png);
      expect(dimensions.getUint32(16), entry.value);
      expect(dimensions.getUint32(20), entry.value);
    }
    final themed =
        File('android/app/src/main/res/mipmap-anydpi-v33/ic_launcher.xml')
            .readAsStringSync();
    expect(
        themed,
        contains(
            '<monochrome android:drawable="@drawable/ic_launcher_monochrome"'));
    expect(
        File('android/app/src/main/res/drawable/ic_launcher_monochrome.xml')
            .existsSync(),
        isTrue);
    expect(
        File('android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml')
            .readAsStringSync(),
        isNot(contains('<inset')));
  });

  test(
      'Linux window, desktop entry and opt-in installer agree on application ID',
      () {
    final runner = File('linux/runner/my_application.cc').readAsStringSync();
    expect(runner,
        contains('gdk_pixbuf_new_from_resource("/com/rizful/molstr/icon.png"'));
    expect(runner, contains('gtk_window_set_icon(window, icon)'));
    final entry =
        File('linux/packaging/com.rizful.molstr.desktop').readAsStringSync();
    expect(entry, contains('Name=MolStr'));
    expect(entry, contains('Icon=com.rizful.molstr'));
    expect(entry, contains('StartupWMClass=com.rizful.molstr'));
    final cmake = File('linux/CMakeLists.txt').readAsStringSync();
    expect(cmake, contains('install(PROGRAMS'));
    expect(cmake, contains('packaging/install-launcher.sh'));
    expect(
        File('linux/runner/resources/molstr.gresource.xml').readAsStringSync(),
        contains('branding/play_store_icon_512.png'));
  });
}
