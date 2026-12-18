import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import '../../core/network/tor_proxy_service.dart';
import 'package:file_picker/file_picker.dart';

import '../../core/nostr/blossom.dart';
import '../../core/nostr/encrypted_attachment.dart';
import '../../ui/render/private_attachment_card.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nip19.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/private_messages.dart';
import '../../core/nostr/relay_service.dart';
import '../../ui/render/note_card.dart' show formatTimestamp, shortNpub;
import '../../ui/theme/app_design_tokens.dart';
import '../../ui/widgets/molstr_avatar.dart';
import 'message_service.dart';
import 'attachment_failure_message.dart';
import 'encrypted_upload_dialog.dart';
import '../../core/nostr/http_url_policy.dart';
import 'dart:async';
import '../../core/nostr/live_subscription.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.partnerPubkey,
    required this.identityService,
    required this.relayService,
    required this.relays,
    required this.loadImages,
    this.initialMessages,
    this.initialProfile,
    this.messageService,
  });

  final String partnerPubkey;
  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  final bool loadImages;
  final List<PrivateMessage>? initialMessages;
  final ProfileMetadata? initialProfile;
  final MessageService? messageService;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _controller = TextEditingController();
  LiveSubscription? _live;
  Timer? _debounce;
  final _scrollController = ScrollController();

  late final MessageService _service;
  List<PrivateMessage> _messages = const [];
  final Map<String, PrivateMessage> _sentThisSession = {};
  ProfileMetadata? _profile;
  String? _myPubkey;
  bool _loading = true;
  bool _sending = false;
  bool _attaching = false;
  EncryptedAttachment? _attachment;
  String? _attachmentOwner;
  int? _attachmentGeneration;
  bool _loadInFlight = false;
  bool _usesExternalSigner = false;
  String? _status;

  String get _partnerKey => widget.partnerPubkey.toLowerCase();

  @override
  void initState() {
    super.initState();
    _service = widget.messageService ??
        MessageService(
          identityService: widget.identityService,
          relayService: widget.relayService,
        );
    _profile = widget.initialProfile;
    if (widget.initialMessages != null && widget.initialMessages!.isNotEmpty) {
      _messages = widget.initialMessages!;
      _loading = false;
    }
    _bootstrap();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _live?.close();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _startLive() {
    final me = _myPubkey;
    if (me == null) return;
    _live?.close();
    _live = LiveSubscription(
      relays: widget.relays,
      filter: giftWrapLiveFilter(me),
      onEvent: (_, __) {
        if (_usesExternalSigner) {
          if (mounted) {
            setState(
                () => _status = 'New message activity. Tap Refresh to check.');
          }
        } else {
          _scheduleReload();
        }
      },
    )..start();
  }

  void _scheduleReload() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () {
      if (mounted && !_sending) _load();
    });
  }

  Future<void> _bootstrap() async {
    final me = await widget.identityService.currentIdentity();
    if (!mounted) return;
    setState(() {
      _myPubkey = me?.pubkey;
      _usesExternalSigner = me != null && me.type != IdentityType.localKey;
      if (_usesExternalSigner || me == null) _loading = false;
    });
    if (me != null) {
      if (!_usesExternalSigner) await _load();
      if (mounted) _startLive();
    }
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _load({bool allowAmberPrompt = false}) async {
    if (_loadInFlight) return;
    final me = _myPubkey;
    if (me == null) return;
    _loadInFlight = true;

    setState(() {
      _loading = true;
      _status = 'Loading…';
    });

    try {
      final messages = await _service.loadMessages(
        pubkey: me,
        relays: widget.relays,
        allowAmberPrompt: allowAmberPrompt,
        shouldContinue: () => mounted,
        onStatus: (status) {
          if (mounted) setState(() => _status = status);
        },
      );

      final byId = <String, PrivateMessage>{
        ..._sentThisSession,
        for (final message in messages)
          if (message.partnerFor(me) == _partnerKey) message.id: message,
      };
      final filtered = byId.values.toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

      var profile = _profile;
      if (profile == null) {
        final query = await widget.relayService.queryEvents(
          {
            'kinds': [0],
            'authors': [_partnerKey],
          },
          widget.relays,
        );
        for (final event in query.events) {
          final parsed = ProfileMetadata.fromKind0(event);
          if (parsed != null) {
            profile = parsed;
            break;
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _messages = filtered;
        _profile = profile;
        _loading = false;
        _status = _service.amberLoadNotice;
      });
      _scrollToBottom();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _status = 'Could not load messages. Check the signer and connection.';
      });
    } finally {
      _loadInFlight = false;
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  void _emoji() {
    showModalBottomSheet<void>(
        context: context,
        builder: (context) => SafeArea(
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Wrap(
                  children: [
                    for (final emoji in [
                      '😀',
                      '😂',
                      '😊',
                      '❤️',
                      '👍',
                      '🙏',
                      '🤔',
                      '🎉',
                      '🔥',
                      '💜',
                      '👋',
                      '✅'
                    ])
                      TextButton(
                          onPressed: () {
                            final selection = _controller.selection;
                            final text = _controller.text;
                            final start = selection.isValid
                                ? selection.start
                                : text.length;
                            final end =
                                selection.isValid ? selection.end : text.length;
                            _controller.value = TextEditingValue(
                                text: text.replaceRange(start, end, emoji),
                                selection: TextSelection.collapsed(
                                    offset: start + emoji.length));
                            Navigator.pop(context);
                          },
                          child:
                              Text(emoji, style: const TextStyle(fontSize: 26)))
                  ],
                ))));
  }

  Future<void> _attach(bool video) async {
    if (_attaching || _sending || _attachment != null) return;
    if (_controller.text.trim().isNotEmpty) {
      _message(
          'Send your text first. Encrypted files are sent as separate messages.');
      return;
    }
    final me = _myPubkey;
    final generation = widget.identityService.mutationGeneration;
    if (me == null) return;
    bool current() =>
        mounted &&
        !widget.identityService.isMutatingCredentials &&
        widget.identityService.mutationGeneration == generation &&
        _myPubkey == me;
    var stage = 'choosing the file';
    setState(() => _attaching = true);
    try {
      final files = await FilePicker.pickFiles(
          type: FileType.custom,
          allowedExtensions: video
              ? ['mp4', 'webm', 'mov']
              : ['jpg', 'jpeg', 'png', 'gif', 'webp']);
      if (files.isEmpty || !current()) return;
      final file = files.single;
      final length = await file.length();
      if (length == null || length > EncryptedAttachment.maxPlainBytes) {
        _message('Choose a file of at most 20 MB.');
        return;
      }
      if (!mounted || !current()) return;
      final selected = await showEncryptedUploadDialog(context);
      if (selected == null || !current()) return;
      final ext = file.name.toLowerCase().split('.').last;
      final mime = {
        'jpg': 'image/jpeg',
        'jpeg': 'image/jpeg',
        'png': 'image/png',
        'gif': 'image/gif',
        'webp': 'image/webp',
        'mp4': 'video/mp4',
        'webm': 'video/webm',
        'mov': 'video/quicktime'
      }[ext];
      if (mime == null) throw const FormatException('Unsupported attachment.');
      stage = 'reading the file';
      final bytes = await file.readAsBytes();
      stage = 'encrypting the file';
      final prepared = await PreparedAttachment.encrypt(bytes, mime);
      if (!current()) return;
      final url = await BlossomUpload.upload(
          bytes: prepared.encrypted,
          filename: 'encrypted.bin',
          mimeType: 'application/octet-stream',
          server: selected,
          expectedPubkey: me,
          onStage: (step) => stage = switch (step) {
                BlossomUploadStage.authorization => 'authorizing the upload',
                BlossomUploadStage.transfer => 'uploading encrypted bytes',
                BlossomUploadStage.response => 'validating the upload response',
              },
          onTransportPhase: (phase) => stage = switch (phase) {
                BoundedHttpPhase.openingRequest =>
                  'opening the upload connection',
                BoundedHttpPhase.sendingRequest =>
                  'sending encrypted bytes / waiting for response headers',
                BoundedHttpPhase.readingResponse =>
                  'reading the upload response',
              },
          identityService: widget.identityService);
      if (!current()) return;
      final identity = await widget.identityService.currentIdentity();
      if (!current() || identity?.pubkey != me) return;
      stage = 'validating attachment metadata';
      setState(() {
        _attachment = prepared.atUrl(url);
        _attachmentOwner = me;
        _attachmentGeneration = generation;
      });
    } catch (error) {
      final reason = attachmentFailureReason(error);
      _message('Attachment failed while $stage. $reason '
          'No message was sent. Any completed upload remains encrypted; no public-upload fallback was used.');
    } finally {
      if (mounted) setState(() => _attaching = false);
    }
  }

  Future<void> _send() async {
    if (_sending || _attaching) return;
    final attachment = _attachment;
    if (attachment != null &&
        (_attachmentOwner != _myPubkey ||
            _attachmentGeneration !=
                widget.identityService.mutationGeneration ||
            widget.identityService.isMutatingCredentials)) {
      setState(() => _attachment = null);
      _message(
          'Account changed. Attach the file again for the active account.');
      return;
    }
    final me = _myPubkey;
    final originalDraft = _controller.text;
    final text = originalDraft.trim();
    if (me == null) {
      _message('Connect a key in Profile to send messages.');
      return;
    }
    if (attachment == null && text.isEmpty) return;

    final generation = widget.identityService.mutationGeneration;
    final partner = _partnerKey;
    final relays = List<String>.of(widget.relays);
    final routing = TorProxyService.activeInstalledService;
    final routeGeneration = routing?.routingGeneration;
    var attachmentAccepted = false;
    var textAccepted = false;
    var selfCopyRejected = false;
    var scopeChanged = false;

    Future<void> guard() async {
      final active = await widget.identityService.currentIdentity();
      if (!mounted ||
          active?.pubkey.toLowerCase() != me.toLowerCase() ||
          widget.identityService.isMutatingCredentials ||
          widget.identityService.mutationGeneration != generation ||
          _partnerKey != partner ||
          !listEquals(widget.relays, relays) ||
          !identical(routing, TorProxyService.activeInstalledService) ||
          routing?.routingGeneration != routeGeneration) {
        scopeChanged = true;
        throw StateError('Message send scope changed.');
      }
    }

    void status(String message) {
      if (!mounted) return;
      setState(() => _status = message);
      _message(message);
    }

    Future<SendResult> sendPart(
        String content, EncryptedAttachment? file) async {
      await guard();
      final result = await _service.sendMessage(
          senderPubkey: me,
          partnerPubkey: partner,
          content: content,
          attachment: file,
          relays: relays);
      // Consume a confirmed part before checking whether another part may send.
      // A subsequent scope change must not leave an acknowledged file queued.
      if (result.deliveredToPartner) {
        selfCopyRejected |= !result.savedForSelf;
        if (file != null) {
          attachmentAccepted = true;
          if (mounted && identical(_attachment, file)) {
            setState(() => _attachment = null);
          }
        } else {
          textAccepted = true;
          if (mounted && _controller.text == originalDraft) _controller.clear();
        }
      }
      await guard();
      if (result.message case final sent?) {
        _sentThisSession[sent.id] = sent;
        setState(() {
          _messages = [..._messages.where((m) => m.id != sent.id), sent]
            ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        });
        _scrollToBottom();
      }
      return result;
    }

    setState(() {
      _sending = true;
      _status = null;
    });
    try {
      if (attachment != null) {
        final result = await sendPart(attachment.url, attachment);
        if (!result.deliveredToPartner) {
          status(
              'Attachment delivery was not confirmed. File and any private text remain drafted; the text was not sent.');
          return;
        }
      }
      if (text.isNotEmpty) {
        final result = await sendPart(text, null);
        if (!result.deliveredToPartner) {
          status(attachmentAccepted
              ? 'Attachment sent. Private text delivery was not confirmed; text kept for retry. The attachment will not be resent.'
              : 'No relay accepted the copy for your partner. Delivery was not confirmed.');
          return;
        }
      }
      final summary = attachmentAccepted && textAccepted
          ? 'Attachment and private text sent as two encrypted messages.'
          : 'Sent.';
      if (selfCopyRejected) {
        status(
            '$summary One or more backup copies to yourself were rejected. This device may not recover those messages after a restart.');
      } else {
        status(summary);
      }
      // No automatic incoming-decryption prompts for Amber or remote signers.
      if (!_usesExternalSigner) {
        await _load();
      } else if (mounted) {
        setState(() => _status = selfCopyRejected
            ? '$summary A backup copy was rejected. Tap Refresh to check for new messages.'
            : '$summary Tap Refresh to check for new messages.');
      }
    } catch (_) {
      // A signer/service may throw before returning an acknowledgement.
      // Recheck scope without asking it to sign or publish anything further.
      try {
        await guard();
      } catch (_) {}
      if (!mounted) return;
      if (scopeChanged) {
        // Never carry an old upload into a changed account/credential scope.
        setState(() => _attachment = null);
        status(attachmentAccepted
            ? 'Attachment was accepted before account, credentials, conversation or routing changed. No further message was sent; any unsent text remains drafted.'
            : 'Account, credentials, conversation or routing changed. Sending stopped; check the original account before retrying.');
      } else if (attachmentAccepted) {
        status(
            'Attachment sent. Private text could not be confirmed; any unsent text remains drafted. The attachment will not be resent. Check delivery before retrying.');
      } else {
        status(
            'Could not confirm sending. The draft is retained. Check delivery before retrying.');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  String _partnerName() {
    final profile = _profile;
    if (profile != null) return profile.bestName;
    return shortNpub(Nip19.npubFromHex(_partnerKey));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final me = _myPubkey;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            MolStrAvatar(
              name: _partnerName(),
              picture: _profile?.picture,
              loadImages: widget.loadImages,
              radius: 16,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                _partnerName(),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : () => _load(allowAmberPrompt: true),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_status != null && !_loading)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(_status!, style: theme.textTheme.bodySmall),
            ),
          Expanded(
            child: ResponsiveCenter(
              maxWidth: MolStrWidths.feedMax,
              child: _buildList(theme, me),
            ),
          ),
          if (_usesExternalSigner)
            const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                    'Sending needs encryption and seal approvals for your partner and your own backup copy. Incoming decryption runs only when you choose Refresh.')),
          const Divider(height: 1),
          SafeArea(
            top: false,
            child: ResponsiveCenter(
              maxWidth: MolStrWidths.feedMax,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    IconButton(
                        tooltip: 'Attach encrypted image',
                        icon: const Icon(Icons.image_outlined),
                        onPressed: me == null ||
                                _sending ||
                                _attaching ||
                                _attachment != null
                            ? null
                            : () => _attach(false)),
                    IconButton(
                        tooltip: 'Attach encrypted video',
                        icon: const Icon(Icons.videocam_outlined),
                        onPressed: me == null ||
                                _sending ||
                                _attaching ||
                                _attachment != null
                            ? null
                            : () => _attach(true)),
                    IconButton(
                        tooltip: 'Insert emoji',
                        icon: const Icon(Icons.emoji_emotions_outlined),
                        onPressed: me == null || _sending || _attaching
                            ? null
                            : _emoji),
                    if (_attaching)
                      const Expanded(child: Text('Encrypting/uploading…')),
                  ]),
                  if (_attachment != null)
                    Row(children: [
                      Expanded(
                          child: Text(
                              'Encrypted ${_attachment!.mimeType.startsWith('image/') ? 'image' : 'video'} ready to send')),
                      IconButton(
                          tooltip: 'Remove attachment draft',
                          onPressed: _sending
                              ? null
                              : () => setState(() => _attachment = null),
                          icon: const Icon(Icons.close))
                    ]),
                  if (_attachment != null)
                    const Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Text(
                            'Optional private text is sent after the file as a separate encrypted message. Additional signer approvals may be needed.')),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          enabled: !_sending && !_attaching && me != null,
                          minLines: 1,
                          maxLines: 4,
                          decoration: InputDecoration(
                            hintText: me == null
                                ? 'Connect a key to send messages'
                                : 'Write a private message…',
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed:
                            _sending || _attaching || me == null ? null : _send,
                        icon: _sending
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.send, size: 18),
                        label: Text(_sending ? 'Sending…' : 'Send'),
                      ),
                    ],
                  )
                ]),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildList(ThemeData theme, String? me) {
    final accountGeneration = widget.identityService.mutationGeneration;
    if (me == null) {
      return const Center(
        child: Text('Connect a key in Profile to read messages.'),
      );
    }
    if (_loading && _messages.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(_status ?? 'Loading messages…'),
          ],
        ),
      );
    }
    if (_messages.isEmpty && _status != null) {
      return const SizedBox.shrink();
    }
    if (_messages.isEmpty && _usesExternalSigner) {
      return const Center(child: Text('Tap Refresh to load messages.'));
    }
    if (_messages.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'No messages yet.\n'
            'Messages you send and receive appear here.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    final tokens = context.tokens;
    return ListView.separated(
      controller: _scrollController,
      padding: const EdgeInsets.all(16),
      itemCount: _messages.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final message = _messages[index];
        final isMine = message.senderPubkey == me.toLowerCase();
        final bubbleColor =
            isMine ? theme.colorScheme.primaryContainer : tokens.surfaceCard;

        return Align(
          alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Card(
              color: bubbleColor,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message.attachment case final attachment?)
                      PrivateAttachmentCard(
                          key: ValueKey(message.id),
                          attachment: attachment,
                          isAccountCurrent: () async {
                            final identity =
                                await widget.identityService.currentIdentity();
                            return mounted &&
                                !widget.identityService.isMutatingCredentials &&
                                widget.identityService.mutationGeneration ==
                                    accountGeneration &&
                                identity?.pubkey.toLowerCase() ==
                                    me.toLowerCase();
                          })
                    else
                      SelectableText(message.content,
                          style: theme.textTheme.bodyMedium),
                    const SizedBox(height: 6),
                    Text(
                      isMine
                          ? 'You · ${formatTimestamp(message.createdAt)}'
                          : '${_partnerName()} · '
                              '${formatTimestamp(message.createdAt)}',
                      style: tabularStyle(
                        tokens.mono.copyWith(
                          fontSize: 11,
                          color: tokens.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
