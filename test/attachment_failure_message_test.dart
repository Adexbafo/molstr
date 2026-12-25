import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/blossom.dart';
import 'package:molstr/features/messages/attachment_failure_message.dart';

class _OpaqueError {
  @override
  String toString() => throw StateError('Must never stringify an error');
}

void main() {
  const secret =
      'authorization=secret; key=private; https://private.invalid/path';
  test('TLS, socket, HTTP and timeout categories remain distinct and redacted',
      () {
    final errors = <Object, String>{
      const HandshakeException(secret): '[TLS_HANDSHAKE]',
      const HandshakeException('CERTIFICATE_VERIFY_FAILED $secret'):
          '[TLS_CERTIFICATE_VERIFY]',
      const TlsException(secret): '[TLS]',
      const SocketException(secret, osError: OSError(secret, 104)):
          '[SOCKET; OS 104]',
      const SocketException(secret): '[SOCKET]',
      const HttpException(secret): '[HTTP_PROTOCOL]',
      const HttpException(
              'Connection closed before full header was received $secret'):
          '[HTTP_HEADERS_INCOMPLETE]',
      const HttpException('Content size below specified contentLength $secret'):
          '[HTTP_BODY_INCOMPLETE]',
      const HttpException('Connection closed while receiving data $secret'):
          '[HTTP_BODY_INCOMPLETE]',
      const SocketException('HTTP routing policy changed.'):
          '[ROUTING_CHANGED]',
      const SocketException(
              'Network routing changed while signing upload authorization.'):
          '[ROUTING_CHANGED]',
      TimeoutException(secret): '[TIMEOUT]',
      PlatformException(
          code: 'amber_rejected',
          message: secret,
          details: secret): '[DECLINED]',
      PlatformException(code: secret, message: secret): '[UNCLASSIFIED]',
      const FormatException(secret): '[UNCLASSIFIED]',
      _OpaqueError(): '[UNCLASSIFIED]',
    };
    for (final entry in errors.entries) {
      final result = attachmentFailureReason(entry.key);
      expect(result, contains(entry.value));
      expect(result, isNot(contains(secret)));
      expect(result, isNot(contains('private.invalid')));
      expect(result, isNot(contains('authorization=')));
    }
  });

  test('numeric host rejection status remains intact, including HTTP 415', () {
    for (final status in [401, 402, 403, 409, 411, 413, 415, 429, 500]) {
      expect(attachmentFailureReason(BlossomUploadRejected(status)),
          contains('HTTP $status'));
    }
    expect(attachmentFailureReason(const BlossomUploadRejected(415)),
        contains('binary-upload support'));
  });

  test('all existing signer-decline codes stay recognized', () {
    for (final code in [
      'amber_rejected',
      'user_rejected',
      'rejected',
      'canceled',
      'cancelled'
    ]) {
      expect(attachmentFailureReason(PlatformException(code: code)),
          contains('[DECLINED]'));
    }
  });
}
