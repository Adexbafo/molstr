import 'dart:io';

/// Resolves Cargo flags for `molstr_bolt11` while enforcing presence of the
/// pinned `Cargo.lock` and `rust-toolchain.toml`.
///
/// Setting `MOLSTR_CARGO_OFFLINE=1` or `CARGO_NET_OFFLINE=true` adds
/// `--offline` alongside `--locked` so sandboxed distribution builds (such as
/// Flathub or offline CI) fail closed without network access.
List<String> resolveBolt11CargoBuildArgs({
  required Uri packageRoot,
  Map<String, String>? environment,
}) {
  final lockFile = File.fromUri(packageRoot.resolve('rust/Cargo.lock'));
  if (!lockFile.existsSync()) {
    throw StateError('Missing pinned rust/Cargo.lock in molstr_bolt11.');
  }
  final toolchainFile = File.fromUri(
    packageRoot.resolve('rust/rust-toolchain.toml'),
  );
  if (!toolchainFile.existsSync()) {
    throw StateError(
      'Missing pinned rust/rust-toolchain.toml in molstr_bolt11.',
    );
  }
  final env = environment ?? Platform.environment;
  final offline =
      env['MOLSTR_CARGO_OFFLINE'] == '1' ||
      env['CARGO_NET_OFFLINE']?.toLowerCase() == 'true';
  return <String>['--locked', if (offline) '--offline'];
}
