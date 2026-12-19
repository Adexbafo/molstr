import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molstr/core/network/tor_proxy_service.dart';
import 'package:molstr/core/nostr/encrypted_attachment.dart';
import 'package:molstr/core/nostr/identity_service.dart';
import 'package:molstr/core/nostr/nostr_event.dart';
import 'package:molstr/core/nostr/private_messages.dart';
import 'package:molstr/core/nostr/relay_service.dart';
import 'package:molstr/features/messages/chat_page.dart';
import 'package:molstr/features/messages/message_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _author = NostrEvent.sign(
    privateKeyHex: '1a' * 32, kind: 1, content: '', createdAt: 1);
final _partner = NostrEvent.sign(
        privateKeyHex: '2b' * 32, kind: 1, content: '', createdAt: 1)
    .pubkey;

class _Identity extends IdentityService {
  int generation = 0;
  String pubkey = _author.pubkey;
  @override
  int get mutationGeneration => generation;
  @override
  Future<Identity?> currentIdentity() async =>
      Identity(pubkey: pubkey, npub: '', type: IdentityType.bunker);
  @override
  Future<NostrEvent> signEvent(
          {required int kind,
          required String content,
          List<List<String>> tags = const [],
          int? createdAt}) async =>
      NostrEvent.sign(
          privateKeyHex: '1a' * 32,
          kind: kind,
          content: content,
          tags: tags,
          createdAt: createdAt ?? 1);
}

base class _File extends PlatformFile {
  _File(this.video);
  final bool video;
  @override
  String get name => video ? 'disposable.mp4' : 'disposable.png';
  @override
  Future<int?> length() async => 4;
  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList([1, 2, 3, 4]);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePickerPlatform {
  bool video = false;
  @override
  Future<List<PlatformFile>> pickFiles(
          {String? dialogTitle,
          String? initialDirectory,
          FileType type = FileType.any,
          List<String>? allowedExtensions,
          Function(FilePickerStatus)? onFileLoading,
          int compressionQuality = 0,
          AndroidOptions androidOptions = const AndroidOptions(),
          DarwinOptions darwinOptions = const DarwinOptions(),
          WindowsOptions windowsOptions = const WindowsOptions(),
          LinuxOptions linuxOptions = const LinuxOptions(),
          WebOptions webOptions = const WebOptions()}) async =>
      [_File(video)];
}

// A memory-only HTTP responder: no sockets, credentials or files leave the test.
class _Headers implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  final bytes = utf8.encode('{"url":"https://example.com/encrypted.bin"}');
  @override
  int get statusCode => 200;
  @override
  int get contentLength => bytes.length;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream<List<int>>.value(bytes).listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  int contentLength = -1;
  @override
  HttpHeaders get headers => _Headers();
  @override
  void add(List<int> data) {}
  @override
  Future<HttpClientResponse> close() async => _Response();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => _Request();
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Http extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client();
}

typedef _Call = ({String text, EncryptedAttachment? attachment});

class _Messages extends MessageService {
  _Messages(_Identity identity)
      : super(identityService: identity, relayService: RelayService());
  final calls = <_Call>[];
  int loads = 0;
  Future<SendResult> Function(int index, _Call call)? outcome;
  @override
  Future<SendResult> sendMessage(
      {required String senderPubkey,
      required String partnerPubkey,
      required String content,
      required List<String> relays,
      EncryptedAttachment? attachment}) async {
    final call = (text: content, attachment: attachment);
    calls.add(call);
    if (outcome != null) return outcome!(calls.length, call);
    return accepted(calls.length, call);
  }

  SendResult accepted(int index, _Call call, {bool self = true}) => SendResult(
      recipientAccepted: 1,
      selfAccepted: self ? 1 : 0,
      relaysTried: 1,
      message: PrivateMessage(
          id: 'sent-$index',
          senderPubkey: _author.pubkey,
          recipients: [_partner],
          content: call.text,
          attachment: call.attachment,
          createdAt: index,
          giftWrapId: 'wrap-$index'));
  @override
  Future<List<PrivateMessage>> loadMessages(
      {required String pubkey,
      required List<String> relays,
      void Function(String)? onStatus,
      bool allowAmberPrompt = false,
      bool Function()? shouldContinue}) async {
    loads++;
    return [];
  }
}

Future<void> _ready(WidgetTester tester, _Identity identity, _Messages messages,
    {bool video = false}) async {
  (FilePickerPlatform.instance as _Picker).video = video;
  await tester.pumpWidget(MaterialApp(
      home: ChatPage(
          partnerPubkey: _partner,
          identityService: identity,
          relayService: RelayService(),
          relays: const [],
          loadImages: false,
          messageService: messages)));
  await tester.pumpAndSettle();
  await tester.tap(find
      .byTooltip(video ? 'Attach encrypted video' : 'Attach encrypted image'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
  await tester.tap(find.byType(DropdownButtonFormField<String>));
  await tester.pumpAndSettle();
  await tester.tap(find.text('nostr.download').last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Encrypt & upload'));
  await tester.pumpAndSettle();
  expect(find.textContaining('ready to send'), findsOneWidget);
  expect(tester.widget<TextField>(find.byType(TextField)).enabled, isTrue);
  expect(messages.calls, isEmpty);
}

String _draft(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField)).controller!.text;
Future<void> _send(WidgetTester tester) async {
  await tester.tap(find.text('Send'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final picker = FilePickerPlatform.instance;
    final previous = HttpOverrides.current;
    FilePickerPlatform.instance = _Picker();
    HttpOverrides.global = _Http();
    addTearDown(() {
      FilePickerPlatform.instance = picker;
      HttpOverrides.global = previous;
    });
  });

  for (final video in [false, true]) {
    testWidgets(
        '${video ? 'video' : 'image'} then text uses two sends and no automatic decrypt load',
        (tester) async {
      final identity = _Identity();
      final messages = _Messages(identity);
      await _ready(tester, identity, messages, video: video);
      await tester.enterText(find.byType(TextField), '  Private follow-up  ');
      await _send(tester);
      expect(messages.calls.length, 2);
      expect(messages.calls[0].text, messages.calls[0].attachment!.url);
      expect(messages.calls[0].attachment!.mimeType,
          video ? 'video/mp4' : 'image/png');
      expect(messages.calls[1].text, 'Private follow-up');
      expect(messages.calls[1].attachment, isNull);
      expect(_draft(tester), isEmpty);
      expect(find.textContaining('ready to send'), findsNothing);
      expect(messages.loads, 0);
      expect(tester.takeException(), isNull);
    },
        variant: TargetPlatformVariant(
            {TargetPlatform.android, TargetPlatform.linux}));
  }

  testWidgets(
      'text rejection retains only text and retry never resends confirmed file',
      (tester) async {
    final identity = _Identity();
    final messages = _Messages(identity);
    messages.outcome = (index, call) async => index == 2
        ? const SendResult(
            recipientAccepted: 0, selfAccepted: 0, relaysTried: 1)
        : messages.accepted(index, call);
    await _ready(tester, identity, messages);
    await tester.enterText(find.byType(TextField), 'Keep this exact draft  ');
    await _send(tester);
    expect(_draft(tester), 'Keep this exact draft  ');
    expect(find.textContaining('ready to send'), findsNothing);
    expect(find.textContaining('The attachment will not be resent.'),
        findsWidgets);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await _send(tester);
    expect(messages.calls.length, 3);
    expect(messages.calls.where((c) => c.attachment != null).length, 1);
    expect(messages.calls.last.text, 'Keep this exact draft');
    expect(_draft(tester), isEmpty);
  });

  testWidgets(
      'file rejection preserves both drafts and never attempts private text',
      (tester) async {
    final identity = _Identity();
    final messages = _Messages(identity);
    messages.outcome = (_, __) async =>
        const SendResult(recipientAccepted: 0, selfAccepted: 0, relaysTried: 1);
    await _ready(tester, identity, messages);
    await tester.enterText(find.byType(TextField), 'Not sent');
    await _send(tester);
    expect(messages.calls.length, 1);
    expect(_draft(tester), 'Not sent');
    expect(find.textContaining('ready to send'), findsOneWidget);
    expect(find.textContaining('text was not sent'), findsWidgets);
  });

  testWidgets('one Send stays busy across both parts and blocks duplicate taps',
      (tester) async {
    final identity = _Identity();
    final messages = _Messages(identity);
    final fileDone = Completer<SendResult>();
    final textDone = Completer<SendResult>();
    messages.outcome =
        (index, _) => index == 1 ? fileDone.future : textDone.future;
    await _ready(tester, identity, messages);
    await tester.enterText(find.byType(TextField), 'Busy text');
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(messages.calls.length, 1);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    fileDone.complete(messages.accepted(1, messages.calls.first));
    await tester.pump();
    expect(messages.calls.length, 2);
    expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    expect(find.textContaining('ready to send'), findsNothing);
    textDone.complete(messages.accepted(2, messages.calls.last));
    await tester.pumpAndSettle();
    expect(messages.calls.length, 2);
    expect(_draft(tester), isEmpty);
  });

  testWidgets(
      'file exception retains both drafts and never sends text automatically',
      (tester) async {
    final identity = _Identity();
    final messages = _Messages(identity);
    messages.outcome = (_, __) async => throw StateError('PRIVATE-DETAILS');
    await _ready(tester, identity, messages);
    await tester.enterText(find.byType(TextField), 'Unsent text');
    await _send(tester);
    expect(messages.calls.length, 1);
    expect(_draft(tester), 'Unsent text');
    expect(find.textContaining('ready to send'), findsOneWidget);
    expect(find.textContaining('PRIVATE-DETAILS'), findsNothing);
    expect(find.textContaining('Check delivery before retrying'), findsWidgets);
  });

  testWidgets(
      'declined text approval keeps text without exposing signer errors',
      (tester) async {
    final identity = _Identity();
    final messages = _Messages(identity);
    messages.outcome = (index, call) async {
      if (index == 2) {
        throw PlatformException(
            code: 'user_rejected', message: 'SECRET-AUTH-DETAILS');
      }
      return messages.accepted(index, call);
    };
    await _ready(tester, identity, messages);
    await tester.enterText(find.byType(TextField), 'Retain after decline');
    await _send(tester);
    expect(_draft(tester), 'Retain after decline');
    expect(find.textContaining('ready to send'), findsNothing);
    expect(find.textContaining('SECRET-AUTH-DETAILS'), findsNothing);
    expect(messages.calls.length, 2);
  });

  for (final change in ['account', 'credentials', 'routing']) {
    testWidgets(
        '$change change after file ack stops text and consumes file draft',
        (tester) async {
      final identity = _Identity();
      final messages = _Messages(identity);
      final prefs = await SharedPreferences.getInstance();
      TorProxyService? route;

      messages.outcome = (index, call) async {
        if (change == 'account') identity.pubkey = _partner;
        if (change == 'credentials') identity.generation++;
        if (change == 'routing') {
          await route!.save(enabled: true, host: '127.0.0.1', port: 9050);
        }
        return messages.accepted(index, call);
      };
      await _ready(tester, identity, messages);
      if (change == 'routing') {
        route = TorProxyService(preferences: prefs)..install();
      }
      await tester.enterText(find.byType(TextField), 'Do not continue');
      await _send(tester);
      expect(messages.calls.length, 1);
      expect(_draft(tester), 'Do not continue');
      expect(find.textContaining('ready to send'), findsNothing);
      expect(find.textContaining('No further message was sent'), findsWidgets);
    });
  }

  testWidgets(
      'file without text is still a single message; emoji and removal retain text',
      (tester) async {
    final identity = _Identity();
    final messages = _Messages(identity);
    await _ready(tester, identity, messages);
    await tester.tap(find.byTooltip('Insert emoji'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('💜'));
    await tester.pumpAndSettle();
    expect(_draft(tester), '💜');
    await tester.tap(find.byTooltip('Remove attachment draft'));
    await tester.pumpAndSettle();
    expect(_draft(tester), '💜');
    await tester.enterText(find.byType(TextField), '');
    await _ready(tester, identity, messages);
    await _send(tester);
    expect(messages.calls.length, 1);
    expect(messages.calls.single.attachment, isNotNull);
  });

  testWidgets(
      'narrow Android composer accepts text after upload without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final identity = _Identity();
    final messages = _Messages(identity);
    await _ready(tester, identity, messages);
    await tester.enterText(find.byType(TextField), 'Small screen private text');
    expect(find.textContaining('Optional private text'), findsOneWidget);
    await _send(tester);
    expect(messages.calls.length, 2);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.android}));

  testWidgets(
      'self-copy rejection remains visible but does not resend accepted file',
      (tester) async {
    final identity = _Identity();
    final messages = _Messages(identity);
    messages.outcome =
        (index, call) async => messages.accepted(index, call, self: index != 1);
    await _ready(tester, identity, messages);
    await tester.enterText(find.byType(TextField), 'Text still gets sent');
    await _send(tester);
    expect(messages.calls.length, 2);
    expect(find.textContaining('backup copy was rejected'), findsOneWidget);
    expect(_draft(tester), isEmpty);
  });
}
