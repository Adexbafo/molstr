import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/core/payments/nwc.dart';

void main() {
  for (final method in ['get_info', 'get_balance']) {
    test('cancelling $method aborts an unfinished installed-route handshake',
        () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = Completer<void>();
      final closed = Completer<void>();
      final sockets = <Socket>[];
      final listener = server.listen((socket) {
        sockets.add(socket);
        // Consume the upgrade request but deliberately never answer it.
        socket.listen((_) {}, onDone: () {
          if (!closed.isCompleted) closed.complete();
        }, onError: (Object _) {
          if (!closed.isCompleted) closed.complete();
        });
        if (!accepted.isCompleted) accepted.complete();
      });
      addTearDown(() async {
        for (final socket in sockets) {
          socket.destroy();
        }
        await listener.cancel();
        await server.close();
      });
      final control = NwcPublicationControl();
      final connection = NwcConnection(
          walletPubkey: 'a' * 64,
          relays: ['ws://127.0.0.1:${server.port}'],
          secret: 'b' * 64);
      final run = sendNwcRequest(
        connection: connection,
        relayService: RelayService(),
        method: method,
        publicationControl: control,
      );
      // Attach the error matcher before deliberately cancelling the operation.
      final stopped = expectLater(
          run, throwsA(isA<NwcRequestCancelledBeforePublication>()));
      await accepted.future.timeout(const Duration(seconds: 3));
      control.cancel();
      await stopped.timeout(const Duration(seconds: 2));
      await closed.future.timeout(const Duration(seconds: 2));
      expect(control.publicationAttempted, isFalse);
      expect(sockets, hasLength(1));
    });
  }
}
