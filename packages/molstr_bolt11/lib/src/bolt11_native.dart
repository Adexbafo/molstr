import 'dart:ffi';

@Native<Int32 Function(Pointer<Uint8>, IntPtr)>(
  symbol: 'molstr_bolt11_validate',
)
external int validateNative(Pointer<Uint8> data, int length);

@Native<
  Int32 Function(
    Pointer<Uint8>,
    IntPtr,
    Pointer<Uint8>,
    IntPtr,
    Pointer<Uint8>,
    IntPtr,
  )
>(symbol: 'molstr_backup_create')
external int createBackupNative(
  Pointer<Uint8> secret,
  int secretLength,
  Pointer<Uint8> backup,
  int backupLength,
  Pointer<Uint8> recovery,
  int recoveryLength,
);

@Native<
  Int32 Function(
    Pointer<Uint8>,
    IntPtr,
    Pointer<Uint8>,
    IntPtr,
    Pointer<Uint8>,
    IntPtr,
  )
>(symbol: 'molstr_backup_restore')
external int restoreBackupNative(
  Pointer<Uint8> backup,
  int backupLength,
  Pointer<Uint8> recovery,
  int recoveryLength,
  Pointer<Uint8> secret,
  int secretLength,
);

@Native<Int32 Function()>(symbol: 'molstr_pq_self_test')
external int pqSelfTestNative();
