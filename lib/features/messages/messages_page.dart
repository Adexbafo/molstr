import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/live_subscription.dart';
import '../../core/nostr/nip19.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/private_messages.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/nostr/unread_inbox.dart';
import '../../ui/render/note_card.dart' show formatTimestamp;
import '../../ui/theme/app_design_tokens.dart';
import '../../ui/widgets/molstr_avatar.dart';
import 'chat_page.dart';
import 'message_service.dart';
import '../../core/navigation/molstr_tab.dart';

/// Turns what the user typed into a lowercase hex public key.
///
/// Accepts an npub (with or without a "nostr:" prefix) or a 64-character
/// hex key. Throws [FormatException] with a message that is safe to show.
String parseRecipientPubkey(String input) {
  var value = input.trim();
  if (value.toLowerCase().startsWith('nostr:')) {
    value = value.substring(6);
  }
  final lower = value.toLowerCase();

  if (lower.startsWith('nsec')) {
    throw const FormatException(
      'That is a private key. Never paste an nsec here.',
    );
  }

  if (lower.startsWith('npub1')) {
    try {
      return Nip19.hexFromNpub(lower).toLowerCase();
    } catch (_) {
      throw const FormatException(
        'That npub is not valid. Check that it was copied completely.',
      );
    }
  }

  if (RegExp(r'^[0-9a-f]{64}$').hasMatch(lower)) {
    return lower;
  }

  throw const FormatException('Enter an npub or a 64-character hex key.');
}

class MessagesPage extends StatefulWidget {
  const MessagesPage({
    super.key,
    required this.identityService,
    required this.relayService,
    required this.relays,
    required this.pubkey,
    this.identityType,
    required this.loadImages,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;
  final String? pubkey;
  final IdentityType? identityType;
  final bool loadImages;

  @override
  MessagesPageState createState() => MessagesPageState();
}

class MessagesPageState extends State<MessagesPage> {
  Future<void> startNewMessage() => _startNewMessage();

  late final MessageService _service;

  List<Conversation> _conversations = const [];
  List<PrivateMessage> _allMessages = const [];
  String? _notice;
  bool get _usesExternalSigner =>
      widget.identityType != null &&
      widget.identityType != IdentityType.localKey;
  Map<String, ProfileMetadata> _profiles = const {};
  String _status = '';
  String? _error;

  LiveSubscription? _live;
  Timer? _debounce;

  bool _loading = false;
  bool _loadedOnce = false;

  int _newestIncomingAt = 0;
  bool _firstMessageLoad = true;

  @override
  void initState() {
    super.initState();
    _service = MessageService(
      identityService: widget.identityService,
      relayService: widget.relayService,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_usesExternalSigner) {
        _load();
      }
    });

    _startLive();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _live?.close();
    super.dispose();
  }

  void _startLive() {
    final me = widget.pubkey;
    if (me == null || widget.relays.isEmpty) {
      return;
    }

    _live?.close();
    _live = LiveSubscription(
      relays: widget.relays,
      filter: giftWrapLiveFilter(me),
      onEvent: (_, __) {
        if (_usesExternalSigner) {
          if (mounted) {
            setState(() =>
                _notice = 'New message activity. Tap Load messages to check.');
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
      if (mounted) {
        _load();
      }
    });
  }

  /// Counts only incoming messages that arrived after the first load.
  /// Outgoing self-copies never increment the badge.
  void _noteIncoming(List<PrivateMessage> messages, String me) {
    final incoming = messages
        .where(
            (message) => message.senderPubkey.toLowerCase() != me.toLowerCase())
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    if (incoming.isEmpty) {
      _firstMessageLoad = false;
      _newestIncomingAt = 0;
      return;
    }

    final newest = incoming.first.createdAt;

    if (_firstMessageLoad) {
      _firstMessageLoad = false;
      _newestIncomingAt = newest;
      return;
    }

    if (UnreadInbox.instance.activeDestination == MolStrTab.messages.index) {
      _newestIncomingAt = newest;
      UnreadInbox.instance.clearMessages(me);
      return;
    }

    final fresh = incoming
        .where((message) => message.createdAt > _newestIncomingAt)
        .length;

    if (fresh > 0) {
      UnreadInbox.instance.addMessages(me, fresh);
    }

    if (newest > _newestIncomingAt) {
      _newestIncomingAt = newest;
    }
  }

  Future<void> _load({bool allowAmberPrompt = false}) async {
    if (_loading) return;
    final pubkey = widget.pubkey;
    if (pubkey == null) {
      return;
    }

    if (widget.relays.isEmpty) {
      setState(() {
        _error = 'No relays are configured. Add one in Settings.';
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _status = 'Starting…';
      _notice = null;
    });

    try {
      final messages = await _service.loadMessages(
        pubkey: pubkey,
        relays: widget.relays,
        allowAmberPrompt: allowAmberPrompt,
        shouldContinue: () => mounted,
        onStatus: (status) {
          if (mounted) {
            setState(() => _status = status);
          }
        },
      );

      if (!mounted) {
        return;
      }

      _noteIncoming(messages, pubkey);

      final partners = <String>{};
      for (final message in messages) {
        final partner = message.partnerFor(pubkey);
        if (partner != null) {
          partners.add(partner);
        }
      }

      final profiles = <String, ProfileMetadata>{};
      if (partners.isNotEmpty) {
        final query = await widget.relayService.queryEvents(
          {
            'kinds': [0],
            'authors': partners.toList(),
          },
          widget.relays,
        );

        for (final event in query.events) {
          final profile = ProfileMetadata.fromKind0(event);
          if (profile == null) {
            continue;
          }
          final existing = profiles[profile.pubkey];
          if (existing == null || profile.createdAt > existing.createdAt) {
            profiles[profile.pubkey] = profile;
          }
        }
      }

      if (!mounted) {
        return;
      }

      setState(() {
        _allMessages = messages;
        _conversations = _service.conversationsFor(messages, pubkey);
        _notice = _service.amberLoadNotice;
        _profiles = profiles;
        _loading = false;
        _loadedOnce = true;
        _status = '';
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _loadedOnce = true;
        _status = '';
        _error = 'Could not load messages. Check your connection and retry.';
      });
    }
  }

  String _preview(PrivateMessage message, String myPubkey) {
    final sender =
        message.senderPubkey == myPubkey.toLowerCase() ? 'You' : 'Them';
    final text = message.content.replaceAll('\n', ' ');
    final trimmed = text.length > 60 ? '${text.substring(0, 60)}…' : text;
    return '$sender: ${message.attachment == null ? trimmed : 'Encrypted attachment'}';
  }

  void _openChat(String partnerPubkey) {
    Navigator.of(context)
        .push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ChatPage(
          partnerPubkey: partnerPubkey,
          identityService: widget.identityService,
          relayService: widget.relayService,
          relays: widget.relays,
          loadImages: widget.loadImages,
          initialProfile: _profiles[partnerPubkey],
          initialMessages: _allMessages
              .where((message) =>
                  message.partnerFor(widget.pubkey!) ==
                  partnerPubkey.toLowerCase())
              .toList(),
          messageService: _service,
        ),
      ),
    )
        .then((_) {
      if (mounted && !_usesExternalSigner) {
        _load();
      }
    });
  }

  Future<void> _startNewMessage() async {
    final me = widget.pubkey;
    if (me == null) {
      return;
    }

    final partner = await showDialog<String>(
      context: context,
      builder: (_) => _NewMessageDialog(myPubkey: me),
    );

    if (partner == null || !mounted) {
      return;
    }

    _openChat(partner);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;
    final pubkey = widget.pubkey;

    if (pubkey == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Connect a key in Profile to use private messages.',
            style: textTheme.bodyMedium?.copyWith(color: tokens.textMuted),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Private messages observed on your selected relays.',
                style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: _startNewMessage,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('New message'),
                  ),
                  OutlinedButton.icon(
                    onPressed:
                        _loading ? null : () => _load(allowAmberPrompt: true),
                    icon: _loading
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh, size: 18),
                    label: Text(_loading ? 'Loading…' : 'Load messages'),
                  ),
                ],
              ),
              if (_notice != null) ...[
                const SizedBox(height: 8),
                Text(_notice!,
                    style:
                        textTheme.bodySmall?.copyWith(color: tokens.textMuted)),
              ],
              if (_loading && _status.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  _status,
                  style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: _buildBody(textTheme, tokens, pubkey)),
      ],
    );
  }

  Widget _emptyState({
    required IconData icon,
    required String title,
    required String body,
    required TextTheme textTheme,
    required AppDesignTokens tokens,
  }) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 46, color: tokens.textMuted),
              const SizedBox(height: 12),
              Text(
                title,
                style: textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 6),
              Text(
                body,
                style: textTheme.bodySmall?.copyWith(
                  color: tokens.textMuted,
                  height: 1.45,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    TextTheme textTheme,
    AppDesignTokens tokens,
    String pubkey,
  ) {
    if (_loading && _conversations.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    final error = _error;
    if (error != null && _conversations.isEmpty) {
      return _emptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load messages',
        body: error,
        textTheme: textTheme,
        tokens: tokens,
      );
    }

    if (_conversations.isEmpty && _notice != null) {
      return _emptyState(
        icon: Icons.lock_outline,
        title: 'Messages not fully loaded',
        body: _notice!,
        textTheme: textTheme,
        tokens: tokens,
      );
    }

    if (_conversations.isEmpty) {
      return _emptyState(
        icon: Icons.mail_outline,
        title: _loadedOnce ? 'No conversations yet' : 'Ready to check relays',
        body: _loadedOnce
            ? 'No private messages found on your relays yet. '
                'Press "New message" to start a conversation.'
            : _usesExternalSigner
                ? 'For this signer account, tap "Load messages" to check your '
                    'relays. Your signer may ask you to approve decryption.'
                : 'Press "Load messages" to check your relays, '
                    'or "New message" to start a conversation.',
        textTheme: textTheme,
        tokens: tokens,
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 24),
      itemCount: _conversations.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final conversation = _conversations[index];
        final profile = _profiles[conversation.partnerPubkey];
        final name =
            profile?.bestName ?? shortNpubLabel(conversation.partnerPubkey);

        return ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 6,
          ),
          leading: MolStrAvatar(
            name: name,
            picture: profile?.picture,
            loadImages: widget.loadImages,
            radius: 20,
          ),
          title: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              _preview(conversation.lastMessage, pubkey),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
            ),
          ),
          trailing: Text(
            formatTimestamp(conversation.lastMessage.createdAt),
            style: tabularStyle(
              tokens.mono.copyWith(
                fontSize: 11,
                color: tokens.textMuted,
              ),
            ),
          ),
          onTap: () => _openChat(conversation.partnerPubkey),
        );
      },
    );
  }
}

class _NewMessageDialog extends StatefulWidget {
  const _NewMessageDialog({required this.myPubkey});

  final String myPubkey;

  @override
  State<_NewMessageDialog> createState() => _NewMessageDialogState();
}

class _NewMessageDialogState extends State<_NewMessageDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final pubkey = parseRecipientPubkey(_controller.text);
      if (pubkey == widget.myPubkey.toLowerCase()) {
        setState(() {
          _error = 'That is your own key. Choose someone else.';
        });
        return;
      }
      Navigator.of(context).pop(pubkey);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New message'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Paste the public key (npub) of the person you want to '
                'message. Check it carefully: MolStr cannot tell whether a '
                'key belongs to the person you expect.',
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'Recipient npub',
                  hintText: 'npub1…',
                  errorText: _error,
                  errorMaxLines: 2,
                ),
                onSubmitted: (_) => _submit(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Open chat'),
        ),
      ],
    );
  }
}
