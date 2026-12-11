import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/payments/zap_sqlite_library.dart';

void main() {
  test('Linux loader prefers the runtime SONAME without a development link',
      () {
    final calls = <String>[];
    final expected = DynamicLibrary.process();
    final actual = openLinuxSqliteFallback((name) {
      calls.add(name);
      return expected;
    });
    expect(actual, same(expected));
    expect(calls, ['libsqlite3.so.0']);
  });

  test('Linux loader tries the unversioned library if the SONAME is missing',
      () {
    final calls = <String>[];
    final expected = DynamicLibrary.process();
    final actual = openLinuxSqliteFallback((name) {
      calls.add(name);
      if (name.endsWith('.so.0')) throw ArgumentError('not found');
      return expected;
    });
    expect(actual, same(expected));
    expect(calls, ['libsqlite3.so.0', 'libsqlite3.so']);
  });

  test('missing libraries do not turn into successful loading', () {
    final calls = <String>[];
    expect(
        () => openLinuxSqliteFallback((name) {
              calls.add(name);
              throw ArgumentError('not found');
            }),
        throwsArgumentError);
    expect(calls, ['libsqlite3.so.0', 'libsqlite3.so']);
  });

  test('Android bundled loader requests only libsqlite3.so and fails closed',
      () {
    final calls = <String>[];
    final expected = DynamicLibrary.process();
    expect(
      openAndroidSqliteBundled((name) {
        calls.add(name);
        return expected;
      }),
      same(expected),
    );
    expect(calls, ['libsqlite3.so']);

    final failedCalls = <String>[];
    expect(
      () => openAndroidSqliteBundled((name) {
        failedCalls.add(name);
        throw ArgumentError('unbundled');
      }),
      throwsArgumentError,
    );
    expect(failedCalls, ['libsqlite3.so']);
  });

  test('probeZapSqliteRuntime validates live runtime and fails closed on error',
      () {
    expect(probeZapSqliteRuntime(), ZapSqliteRuntimeStatus.ready);
    expect(
      probeZapSqliteRuntime(minVersionNumber: 999999999),
      ZapSqliteRuntimeStatus.unavailable,
    );
    expect(
      probeZapSqliteRuntime(openSqlite: () => throw ArgumentError('missing')),
      ZapSqliteRuntimeStatus.unavailable,
    );
  });
}
