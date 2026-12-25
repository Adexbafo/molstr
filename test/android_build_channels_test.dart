import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android development IDs and labels do not occupy the stable package',
      () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final manifest =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(gradle, contains('applicationId = "com.rizful.molstr"'));
    expect(gradle, contains('namespace = "com.rizful.molstr"'));
    expect(gradle, contains('applicationIdSuffix = ".debug"'));
    expect(gradle, contains('applicationIdSuffix = ".profile"'));
    for (final label in ['MolStr', 'MolStr Dev', 'MolStr Profile']) {
      expect(gradle, contains('manifestPlaceholders["appLabel"] = "$label"'));
    }
    expect(manifest, contains(r'android:label="${appLabel}"'));
    expect(manifest, contains('android:name="com.rizful.molstr.MainActivity"'));
    // Dart/native method channels remain paired; application ID is not their namespace.
    final native =
        File('android/app/src/main/kotlin/com/rizful/molstr/MainActivity.kt')
            .readAsStringSync();
    expect(native, contains('package com.rizful.molstr'));
    expect(native, contains('"com.rizful.molstr/identity"'));
    expect(manifest, contains('android:allowBackup="false"'));
  });

  test(
      'release signing stays fail closed; development suffixes never apply to release',
      () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final release = gradle.substring(gradle.indexOf('        release {'));
    expect(release, contains('isDebuggable = false'));
    expect(release, contains('signingConfigs.findByName("release")'));
    expect(release, isNot(contains('applicationIdSuffix')));
    expect(release, isNot(contains('signingConfigs.getByName("debug")')));
    expect(gradle, contains('dependsOn(verifyReleaseSigning)'));
    expect(gradle, contains('Release signing is not configured.'));
  });
}
