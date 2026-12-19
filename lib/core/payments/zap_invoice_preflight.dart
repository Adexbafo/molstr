import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../nostr/nip19.dart';

enum ZapInvoiceNetwork { bitcoin, testnet, signet, regtest }

/// Fields extracted after the preliminary checks, not proof of payment.
class ZapInvoicePreflight {
  const ZapInvoicePreflight({required this.network, required this.paymentHash});
  final ZapInvoiceNetwork network;
  final String paymentHash;
}

/// Parsed BOLT11 payment fields after amount, network, expiry, and structural
/// non-conflicting description checks. Does NOT verify BOLT11 node signature.
class Bolt11PaymentPreflight {
  const Bolt11PaymentPreflight({
    required this.network,
    required this.paymentHash,
    this.descriptionHash,
    this.literalDescription,
  });

  final ZapInvoiceNetwork network;
  final String paymentHash;
  final String? descriptionHash;
  final String? literalDescription;
}

/// Parses and validates BOLT11 amount, network, payment hash, expiry, and
/// mutually-exclusive description (`d`) or description-hash (`h`) fields.
Bolt11PaymentPreflight preflightBolt11PaymentFields({
  required String invoice,
  required int expectedMsats,
  DateTime? now,
}) {
  if (invoice.length > 4096 || expectedMsats <= 0) {
    throw const FormatException('Invalid zap invoice or amount.');
  }

  final decoded = Nip19.decode(invoice);
  final match = RegExp(r'^ln(bcrt|tbs|bc|tb)([1-9][0-9]*)([munp]?)$')
      .firstMatch(decoded.hrp);
  if (match == null) {
    throw const FormatException('Invoice must specify a Bitcoin amount.');
  }

  final network = switch (match.group(1)) {
    'bc' => ZapInvoiceNetwork.bitcoin,
    'tb' => ZapInvoiceNetwork.testnet,
    'tbs' => ZapInvoiceNetwork.signet,
    'bcrt' => ZapInvoiceNetwork.regtest,
    _ => throw const FormatException('Invalid invoice network.'),
  };
  final number = BigInt.parse(match.group(2)!);
  final BigInt amount;
  switch (match.group(3)) {
    case 'm':
      amount = number * BigInt.from(100000000);
    case 'u':
      amount = number * BigInt.from(100000);
    case 'n':
      amount = number * BigInt.from(100);
    case 'p':
      if (number % BigInt.from(10) != BigInt.zero) {
        throw const FormatException(
            'Invoice amount is below one millisatoshi.');
      }
      amount = number ~/ BigInt.from(10);
    default:
      amount = number * BigInt.from(100000000000);
  }
  final maximum = BigInt.parse('2100000000000000000');
  if (amount > maximum || amount != BigInt.from(expectedMsats)) {
    throw const FormatException('Invoice amount does not match the zap.');
  }

  final words = decoded.words;
  // Seven timestamp words followed by tagged fields and 104 signature words.
  if (words.length < 7 + 104) {
    throw const FormatException('Invoice is truncated.');
  }
  final end = words.length - 104;
  var timestamp = 0;
  for (final word in words.take(7)) {
    timestamp = (timestamp << 5) | word;
  }
  var offset = 7;
  String? paymentHash;
  String? descriptionHash;
  String? literalDescription;
  var descriptionCount = 0;
  int? expiry;
  while (offset < end) {
    if (offset + 3 > end) {
      throw const FormatException('Invoice has a truncated field.');
    }
    final type = words[offset];
    final length = (words[offset + 1] << 5) | words[offset + 2];
    offset += 3;
    if (offset + length > end) {
      throw const FormatException('Invoice has a truncated field.');
    }
    final field = words.sublist(offset, offset + length);
    offset += length;
    if (type == 1 || type == 23) {
      if (length != 52) {
        throw const FormatException('Invalid invoice hash.');
      }
      final bytes = Nip19.convertBits(data: field, from: 5, to: 8, pad: false);
      if (bytes.length != 32) {
        throw const FormatException('Invalid invoice hash.');
      }
      final hex = Nip19.bytesToHex(bytes);
      if (type == 1) {
        if (paymentHash != null) {
          throw const FormatException('Duplicate invoice payment hash.');
        }
        paymentHash = hex;
      } else {
        if (descriptionHash != null) {
          throw const FormatException('Duplicate invoice description hash.');
        }
        descriptionHash = hex;
      }
    } else if (type == 13) {
      descriptionCount++;
      if (descriptionCount > 1) {
        throw const FormatException('Duplicate invoice description.');
      }
      final bytes = Nip19.convertBits(data: field, from: 5, to: 8, pad: false);
      try {
        literalDescription = utf8.decode(bytes);
      } catch (_) {
        throw const FormatException('Invalid UTF-8 invoice description.');
      }
    } else if (type == 6) {
      if (expiry != null || length > 12) {
        throw const FormatException('Invalid invoice expiry.');
      }
      var value = 0;
      for (final word in field) {
        value = (value << 5) | word;
      }
      expiry = value;
    }
  }

  final hasExclusiveHash = descriptionHash != null && descriptionCount == 0;
  final hasExclusiveLiteral = descriptionHash == null &&
      descriptionCount == 1 &&
      literalDescription != null;
  if (paymentHash == null || (!hasExclusiveHash && !hasExclusiveLiteral)) {
    throw const FormatException('Invoice does not commit to the zap request.');
  }
  final current = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
  if (timestamp > current + 60 || current >= timestamp + (expiry ?? 3600)) {
    throw const FormatException('Invoice is expired or dated in the future.');
  }
  return Bolt11PaymentPreflight(
    network: network,
    paymentHash: paymentHash,
    descriptionHash: descriptionHash,
    literalDescription: literalDescription,
  );
}

/// Preliminary, fail-closed checks for an outgoing zap invoice.
///
/// This is NOT BOLT11 signature verification or payee authentication. The
/// Lightning wallet must independently validate the invoice before paying it.
/// Do not use this to authorize a receipt or an automatic wallet payment.
/// [requestJson] must be the exact UTF-8 string sent in the LNURL `nostr`
/// parameter, not a decoded and re-serialized copy.
///
/// Accepts either BOLT11 `h` (`SHA256(requestJson)`) or BOLT11 `d` equal to
/// the exact `requestJson` string (used by providers such as Wallet of Satoshi
/// that embed the signed NIP-57 request directly as the UTF-8 description).
ZapInvoicePreflight preflightZapInvoice({
  required String invoice,
  required int expectedMsats,
  required String requestJson,
  DateTime? now,
}) {
  final parsed = preflightBolt11PaymentFields(
    invoice: invoice,
    expectedMsats: expectedMsats,
    now: now,
  );
  final requestHash = sha256.convert(utf8.encode(requestJson)).toString();
  final commitsByHash = parsed.descriptionHash != null &&
      parsed.literalDescription == null &&
      parsed.descriptionHash == requestHash;
  final commitsByLiteral = parsed.descriptionHash == null &&
      parsed.literalDescription != null &&
      parsed.literalDescription == requestJson;
  if (!commitsByHash && !commitsByLiteral) {
    throw const FormatException('Invoice does not commit to the zap request.');
  }
  return ZapInvoicePreflight(
    network: parsed.network,
    paymentHash: parsed.paymentHash,
  );
}
