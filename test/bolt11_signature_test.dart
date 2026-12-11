import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/nip19.dart';
import 'package:molstr_bolt11/molstr_bolt11.dart';

// BOLT 11 examples, CC BY 4.0: https://github.com/lightning/bolts/blob/master/11-payment-encoding.md
// explicitN was generated with LDK InvoiceBuilder, test-only private key 0x01 repeated.
const specLow =
    'lnbc1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygspp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpl2pkx2ctnv5sxxmmwwd5kgetjypeh2ursdae8g6twvus8g6rfwvs8qun0dfjkxaq9qrsgq357wnc5r2ueh7ck6q93dj32dlqnls087fxdwk8qakdyafkq3yap9us6v52vjjsrvywa6rt52cm9r9zqt8r2t7mlcwspyetp5h2tztugp9lfyql';
const specHigh =
    'lnbc1pvjluezsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygspp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpl2pkx2ctnv5sxxmmwwd5kgetjypeh2ursdae8g6twvus8g6rfwvs8qun0dfjkxaq9qrsgq357wnc5r2ueh7ck6q93dj32dlqnls087fxdwk8qakdyafkq3yap2r09nt4ndd0unm3z9u5t48y6ucv4r5sg7lk98c77ctvjczkspk5qprc90gx';
const unrecoverable =
    'lnbc2500u1pvjluezpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdq5xysxxatsyp3k7enxv4jsxqzpusp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs9qrsgqwgt7mcn5yqw3yx0w94pswkpq6j9uh6xfqqqtsk4tnarugeektd4hg5975x9am52rz4qskukxdmjemg92vvqz8nvmsye63r5ykel43pgz7zq0g2';
const highN =
    'lnbc25m1p70xwfzpp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypqdpl2pkx2ctnv5sxxmmwwd5kgetjypeh2ursdae8g6twvus8g6rfwvs8qun0dfjkxaqnp4q0n326hr8v9zprg8gsvezcch06gfaqqhde2aj730yg0durunfhv66sp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs9qrsgqsp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygsp5cfzp9ugllvk03rltd6hvndxj26ux6gcxc5azyxk060rj9tzghct5zvjlps76gx8wpq5yuu79688k8gnm2c0al6v608s96l0xzrrlqqwnzxmu';
const explicitN =
    'lnbc1pj48ugqdqlwp6kymrfvvs8getnwssxv6tcw36hyegpp5qgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqyqszqgpqsp5qvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvpsxqcrqvps9qrsgqcqpjnp4qvdcf32k0vfxgsyet5ldt246q4jaw8scx3sysx0lnstlt6w4m5rc7y0nwyfswchwr6gtkweup8kfl8e5kyx0etr9ntkdv6r9qcazw2dtsqw6q0knszjufd3gfyt6ravgecs4yh6mc4n9sm4g7ckj8csr2r7qquwmwyu';

String changeWords(String invoice, void Function(List<int>) change) {
  final decoded = Nip19.decode(invoice);
  final words = List<int>.of(decoded.words);
  change(words);
  return Nip19.encode(decoded.hrp, words);
}

String changeSignature(String invoice, void Function(List<int>) change) =>
    changeWords(invoice, (words) {
      final start = words.length - 104;
      final bytes = Nip19.convertBits(
          data: words.sublist(start), from: 5, to: 8, pad: false);
      change(bytes);
      words.replaceRange(start, words.length,
          Nip19.convertBits(data: bytes, from: 8, to: 5, pad: true));
    });

void main() {
  test('accepts published low and high S recovery vectors, including uppercase',
      () {
    for (final value in [specLow, specHigh, explicitN]) {
      expect(isBolt11SignatureValid(value), isTrue);
      expect(isBolt11SignatureValid(value.toUpperCase()), isTrue);
    }
  });

  test('rejects bad checksum, mixed case, unrecoverable and bounded inputs',
      () {
    expect(isBolt11SignatureValid('L${specLow.substring(1)}'), isFalse);
    expect(
        isBolt11SignatureValid('${specLow.substring(0, specLow.length - 1)}q'),
        isFalse);
    expect(isBolt11SignatureValid(unrecoverable), isFalse);
    expect(isBolt11SignatureValid(''), isFalse);
    expect(isBolt11SignatureValid('x' * 4097), isFalse);
    expect(isBolt11SignatureValid('lnbcé'), isFalse);
  });

  test('explicit n verifies signed bytes and accepts only low S', () {
    expect(isBolt11SignatureValid(changeWords(explicitN, (w) => w[0] ^= 1)),
        isFalse);
    expect(isBolt11SignatureValid(highN), isFalse);
    final highTwin = changeSignature(explicitN, (bytes) {
      final order = BigInt.parse(
          'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141',
          radix: 16);
      final s = bytes
          .sublist(32, 64)
          .fold(BigInt.zero, (a, b) => (a << 8) | BigInt.from(b));
      var high = order - s;
      for (var i = 63; i >= 32; i--) {
        bytes[i] = (high & BigInt.from(255)).toInt();
        high >>= 8;
      }
      bytes[64] ^= 1;
    });
    expect(isBolt11SignatureValid(highTwin), isFalse);
  });

  test('explicit n uses the declared key, not recovery, for IDs zero to three',
      () {
    for (var id = 0; id <= 3; id++) {
      expect(
          isBolt11SignatureValid(changeSignature(explicitN, (b) => b[64] = id)),
          isTrue);
    }
  });

  test('without n, recovery alone does not bind invoice to a known key', () {
    // After changing a signed word and recomputing checksum, a different key
    // can be recovered. It is NOT evidence of the original provider/payee.
    final changed = changeWords(specLow, (w) => w[0] ^= 1);
    expect(isBolt11SignatureValid(changed), isTrue);
  });

  test('rejects zero and out-of-range scalars and recovery IDs', () {
    for (final value in [explicitN, specLow]) {
      expect(
          isBolt11SignatureValid(
              changeSignature(value, (b) => b.fillRange(0, 32, 0))),
          isFalse);
      expect(
          isBolt11SignatureValid(
              changeSignature(value, (b) => b.fillRange(32, 64, 0))),
          isFalse);
      expect(
          isBolt11SignatureValid(
              changeSignature(value, (b) => b.fillRange(0, 32, 255))),
          isFalse);
      expect(
          isBolt11SignatureValid(
              changeSignature(value, (b) => b.fillRange(32, 64, 255))),
          isFalse);
      expect(isBolt11SignatureValid(changeSignature(value, (b) => b[64] = 4)),
          isFalse);
    }
  });

  test(
      'probeBolt11NativeRuntime passes live native self-check and fails closed',
      () {
    expect(probeBolt11NativeRuntime(), Bolt11NativeRuntimeStatus.ready);
    expect(
      probeBolt11NativeRuntime(verify: (_) => false),
      Bolt11NativeRuntimeStatus.unavailable,
    );
    expect(
      probeBolt11NativeRuntime(verify: (_) => true),
      Bolt11NativeRuntimeStatus.unavailable,
    );
    expect(
      probeBolt11NativeRuntime(verify: (_) => throw StateError('missing ffi')),
      Bolt11NativeRuntimeStatus.unavailable,
    );
    var call = 0;
    expect(
      probeBolt11NativeRuntime(verify: (_) {
        call++;
        // Accept valid vector, reject tampered checksum, wrongly accept high-S.
        return call == 1 || call == 3;
      }),
      Bolt11NativeRuntimeStatus.unavailable,
    );
  });
}
