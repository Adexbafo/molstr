import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/nostr/blossom.dart';

/// Allowlisted diagnostics only. Never interpolate error messages, URIs,
/// response bodies, signer details, or exception.toString(). Known message
/// patterns may select static categories, but are never displayed verbatim.
String attachmentFailureReason(Object error) {
  if (error is BlossomUploadRejected) return error.safeMessage;
  if (error is TimeoutException) {
    return 'The operation timed out [TIMEOUT].';
  }
  // HandshakeException is a TlsException: order matters here.
  if (error is HandshakeException) {
    if (error.message.contains('CERTIFICATE_VERIFY_FAILED')) {
      return 'TLS certificate verification failed [TLS_CERTIFICATE_VERIFY]. Certificate checks remain enabled.';
    }
    return 'TLS negotiation failed [TLS_HANDSHAKE]. Certificate checks remain enabled.';
  }
  if (error is TlsException) {
    return 'The TLS connection failed [TLS]. Certificate checks remain enabled.';
  }
  if (error is SocketException) {
    if (error.message == 'HTTP routing policy changed.' ||
        error.message ==
            'Network routing changed while signing upload authorization.') {
      return 'Network routing changed during the operation [ROUTING_CHANGED].';
    }
    final code = error.osError?.errorCode;
    return 'The network socket failed [SOCKET${code == null ? '' : '; OS $code'}].';
  }
  if (error is HttpException) {
    final message = error.message.toLowerCase();
    if (message.contains('connection closed before full header')) {
      return 'The HTTP connection closed before complete response headers arrived [HTTP_HEADERS_INCOMPLETE].';
    }
    if (message.contains('content size below specified contentlength') ||
        message.contains('connection closed while receiving data')) {
      return 'The HTTP response body ended unexpectedly [HTTP_BODY_INCOMPLETE].';
    }
    return 'The HTTP connection or response failed [HTTP_PROTOCOL].';
  }
  if (error is PlatformException &&
      {'amber_rejected', 'user_rejected', 'rejected', 'canceled', 'cancelled'}
          .contains(error.code)) {
    return 'The signer or file selection request was declined [DECLINED].';
  }
  return 'The operation could not complete [UNCLASSIFIED].';
}
