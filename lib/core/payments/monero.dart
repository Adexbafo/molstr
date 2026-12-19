import 'dart:typed_data';

import 'package:pointycastle/digests/keccak.dart';

/// Mainnet standard/subaddress/integrated address encoding and checksum checks.
/// This does not prove recipient ownership or validate elliptic-curve keys;
/// the external wallet remains responsible for its own complete preflight.
bool isValidMoneroAddress(String address) {
  final value = address.trim();
  if (value.length != 95 && value.length != 106) return false;
  const alphabet = '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  final decoded = Uint8List(value.length == 95 ? 69 : 77);
  var offset = 0;
  for (var start = 0; start < value.length; start += 11) {
    final end = start + 11 > value.length ? value.length : start + 11;
    final size = end - start;
    // Both supported address lengths have a final seven-character / five-byte block.
    if (size != 11 && size != 7) return false;
    final bytes = size == 11 ? 8 : 5;
    var block = BigInt.zero;
    for (var index = start; index < end; index++) {
      final digit = alphabet.indexOf(value[index]);
      if (digit < 0) return false;
      block = block * BigInt.from(58) + BigInt.from(digit);
    }
    if (block >= (BigInt.one << (bytes * 8))) return false;
    for (var index = bytes - 1; index >= 0; index--) {
      decoded[offset + index] = (block & BigInt.from(255)).toInt();
      block >>= 8;
    }
    offset += bytes;
  }
  if (offset != decoded.length) return false;
  // Network/type tags: 18 standard, 42 subaddress, 19 integrated; mainnet only.
  if (decoded.length == 69) {
    if (decoded[0] != 18 && decoded[0] != 42) return false;
  } else if (decoded[0] != 19) {
    return false;
  }
  // Monero uses legacy Keccak-256, not FIPS SHA3-256 or Bitcoin Base58Check.
  final payloadLength = decoded.length - 4;
  final checksum = KeccakDigest(256)
      .process(Uint8List.sublistView(decoded, 0, payloadLength));
  for (var index = 0; index < 4; index++) {
    if (checksum[index] != decoded[payloadLength + index]) return false;
  }
  return true;
}

String normalizeXmrAmount(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('Enter an amount.');
  }
  final regex = RegExp(r'^(0|[1-9]\d*)(\.\d{1,12})?$');
  if (!regex.hasMatch(trimmed)) {
    throw const FormatException('Enter XMR like 0.1 (up to 12 decimals).');
  }
  final parts = trimmed.split('.');
  if (trimmed.length > 40) {
    throw const FormatException('Amount exceeds the supported XMR range.');
  }
  final whole = BigInt.parse(parts[0]);
  final frac = parts.length > 1 ? parts[1] : '';
  final hasNonZeroFrac = frac.contains(RegExp(r'[1-9]'));
  if (whole == BigInt.zero && !hasNonZeroFrac) {
    throw const FormatException('Amount must be greater than zero.');
  }
  final atomic =
      whole * BigInt.from(1000000000000) + BigInt.parse(frac.padRight(12, '0'));
  if (atomic > BigInt.parse('18446744073709551615')) {
    throw const FormatException('Amount exceeds the supported XMR range.');
  }
  if (parts.length == 1) return parts[0];
  var f = frac;
  while (f.endsWith('0')) {
    f = f.substring(0, f.length - 1);
  }
  if (f.isEmpty) return parts[0];
  return '${parts[0]}.$f';
}

String buildMoneroUri({
  required String address,
  String? amountXmr,
  String? description,
}) {
  final trimmedAddr = address.trim();
  if (!isValidMoneroAddress(trimmedAddr)) {
    throw const FormatException('Invalid Monero address.');
  }
  String? normalizedAmount;
  if (amountXmr != null && amountXmr.trim().isNotEmpty) {
    normalizedAmount = normalizeXmrAmount(amountXmr);
  }
  final desc = description?.trim() ?? '';
  if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(desc)) {
    throw const FormatException('Description contains control characters.');
  }
  if (desc.length > 200) {
    throw const FormatException('Description too long (max 200).');
  }
  final query = <String, String>{};
  if (normalizedAmount != null) query['tx_amount'] = normalizedAmount;
  if (desc.isNotEmpty) query['tx_description'] = desc;
  final uri = Uri(
    scheme: 'monero',
    path: trimmedAddr,
    queryParameters: query.isEmpty ? null : query,
  );
  return uri.toString();
}
