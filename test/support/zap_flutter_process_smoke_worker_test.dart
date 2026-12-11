import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Invoked only by the external Linux smoke supervisor. No journal, wallet,
// NWC transport, app state or payment is involved in this process test.
void main() {
  final socketPath = Platform.environment['MOLSTR_SMOKE_SOCKET'];
  final token = Platform.environment['MOLSTR_SMOKE_TOKEN'];
  final phase = Platform.environment['MOLSTR_SMOKE_PHASE'];
  final enabled =
      Platform.isLinux &&
      socketPath != null &&
      token != null &&
      (phase == 'sender' || phase == 'observer');

  test(
    'external supervisor process smoke',
    () async {
      final socket = await Socket.connect(
        InternetAddress(socketPath!, type: InternetAddressType.unix),
        0,
      );
      socket.writeln(jsonEncode({'token': token, 'phase': phase, 'pid': pid}));
      await socket.flush();
      if (phase == 'sender') {
        // The supervisor kills this exact OS process. This is a smoke checkpoint,
        // not a journal reservation, a real app restart, or an NWC checkpoint.
        await Completer<void>().future;
      } else {
        await socket.close();
      }
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
