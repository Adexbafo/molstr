import 'package:hooks/hooks.dart';
import 'package:molstr_bolt11/src/cargo_build_args.dart';
import 'package:native_toolchain_rust/native_toolchain_rust.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    final cargoArgs = resolveBolt11CargoBuildArgs(
      packageRoot: input.packageRoot,
    );
    await RustBuilder(
      assetName: 'src/bolt11_native.dart',
      extraCargoBuildArgs: cargoArgs,
    ).run(input: input, output: output);
  });
}
