import 'dart:ffi';

@Native<Int32 Function(Pointer<Uint8>, IntPtr)>(
  symbol: 'molstr_bolt11_validate',
)
external int validateNative(Pointer<Uint8> data, int length);
