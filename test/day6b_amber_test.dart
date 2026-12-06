import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/nostr/amber_signer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.rizful.molstr/identity');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Amber encryption and decryption unwrap the Android result map',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'nip44Encrypt') return {'result': 'encrypted'};
      if (call.method == 'nip44Decrypt') return {'result': 'plaintext'};
      throw MissingPluginException();
    });
    const signer = AmberSigner();
    expect(
        await signer.encryptNip44(
            plaintext: 'plaintext',
            recipientPubkey: 'key',
            currentUser: 'user',
            packageName: 'amber'),
        'encrypted');
    expect(
        await signer.decryptNip44(
            ciphertext: 'encrypted',
            senderPubkey: 'key',
            currentUser: 'user',
            packageName: 'amber'),
        'plaintext');
  });
  test('Amber rejects an empty encryption response', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => {'result': null});
    expect(
        () => const AmberSigner().encryptNip44(
            plaintext: 'x',
            recipientPubkey: 'key',
            currentUser: 'user',
            packageName: 'amber'),
        throwsStateError);
  });
}
