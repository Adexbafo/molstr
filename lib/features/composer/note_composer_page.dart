import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../core/media/video_policy.dart';
import '../../core/nostr/blossom.dart';
import '../../core/nostr/identity_service.dart';
import '../../core/nostr/nostr_event.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/text/hashtags.dart';
import '../../ui/widgets/emoji_picker.dart';
import '../../core/nostr/note_pow.dart';
import '../../ui/render/hashtag_brand_mark.dart';
import '../../ui/render/note_text.dart';
import '../../ui/theme/app_design_tokens.dart';

// Poll events: kind 1068, responses kind 1018 (NIP-88).
const _pollKind = 1068;

class NoteComposerPage extends StatefulWidget {
  const NoteComposerPage({
    super.key,
    required this.identityService,
    required this.relayService,
    required this.relays,
    this.initialText,
  });

  final IdentityService identityService;
  final RelayService relayService;
  final List<String> relays;

  /// Pre-filled note body (e.g. the Feedback composer seeds a mention of
  /// the #molstr hashtag).
  final String? initialText;

  @override
  State<NoteComposerPage> createState() => _NoteComposerPageState();
}

class _NoteComposerPageState extends State<NoteComposerPage> {
  final _controller = TextEditingController();
  final _optionControllers = List.generate(
    2,
    (_) => TextEditingController(),
  );
  final _titleController = TextEditingController();
  final _summaryController = TextEditingController();

  String _mode = 'note'; // 'note' | 'poll' | 'article'
  bool _multipleChoice = false;
  int _pollDurationHours = 24;
  int _powBits = 0;

  /// Beta day-2 #1: render the note as the feed will before publishing.
  bool _previewing = false;
  bool _publishing = false;
  bool _attaching = false;
  String _blossomServer = 'https://blossom.primal.net';
  NostrEvent? _cachedSignedEvent;
  String? _cachedDraftKey;

  List<String> _hashtags = const [];

  @override
  void initState() {
    super.initState();
    _hashtags = Hashtags.extract(_controller.text);
  }

  void _onControllerChanged(String value) {
    final next = Hashtags.extract(value);
    if (!_sameList(next, _hashtags)) {
      setState(() => _hashtags = next);
      return;
    }
    setState(() {});
  }

  bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _controller.dispose();
    for (final c in _optionControllers) {
      c.dispose();
    }
    _titleController.dispose();
    _summaryController.dispose();
    super.dispose();
  }

  void _addOption() {
    if (_optionControllers.length >= 6) return;
    setState(() => _optionControllers.add(TextEditingController()));
  }

  Future<void> _insertGif() async {
    final urlController = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Insert image URL'),
        content: TextField(
          controller: urlController,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
            labelText: 'Direct image URL',
            hintText: 'https://example.com/animation.gif',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(urlController.text.trim()),
            child: const Text('Insert'),
          ),
        ],
      ),
    );
    urlController.dispose();

    if (url == null || url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || !uri.hasAuthority) {
      _showMessage('Use a full https:// image URL.');
      return;
    }
    _appendMediaUrl(url);
  }

  Future<void> _insertEmoji() async {
    final emoji = await showEmojiPickerSheet(context);
    if (emoji == null || emoji.isEmpty || !mounted) return;
    final text = _controller.text;
    final selection = _controller.selection;
    final offset =
        selection.baseOffset >= 0 && selection.baseOffset <= text.length
            ? selection.baseOffset
            : text.length;
    final next = text.replaceRange(offset, offset, emoji);
    _controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: offset + emoji.length),
    );
    _onControllerChanged(next);
  }

  void _appendMediaUrl(String url) {
    final text = _controller.text;
    final separator = text.isEmpty || text.endsWith('\n') ? '' : '\n';
    _controller.text = '$text$separator$url';
    _controller.selection = TextSelection.collapsed(
      offset: _controller.text.length,
    );
    final initial = widget.initialText;
    if (initial != null && initial.isNotEmpty) {
      _controller.text = initial;
    }
    _onControllerChanged(_controller.text);
  }

  Future<void> _attachImage() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg', 'gif', 'webp'],
    );
    if (result.isEmpty) return;
    final picked = result.single;

    final bytes = await picked.readAsBytes();
    if (bytes.length > 5 * 1024 * 1024) {
      _showMessage('Image is larger than 5 MB.');
      return;
    }

    setState(() => _attaching = true);
    try {
      final url = await BlossomUpload.upload(
        bytes: bytes,
        filename: picked.name,
        mimeType: _mimeFromExtension(picked.name),
        server: _blossomServer,
        identityService: widget.identityService,
      );
      if (!mounted) return;
      _appendMediaUrl(url);
      _showMessage('Image uploaded. URL added to your note.');
    } catch (error) {
      _showMessage(
        'Upload failed: ${error.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) setState(() => _attaching = false);
    }
  }

  Future<void> _attachVideo() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp4', 'webm', 'mov'],
    );

    if (result.isEmpty) return;

    final picked = result.single;
    final mimeType = VideoPolicy.mimeTypeForFilename(picked.name);

    if (mimeType == null) {
      _showMessage('Choose an MP4, WebM, or MOV video.');
      return;
    }

    final size = await picked.length();
    if (size == null || !VideoPolicy.acceptsSize(size)) {
      _showMessage('Video must be between 1 byte and 25 MiB.');
      return;
    }

    final sizeMiB = size / (1024 * 1024);

    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Upload video?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('File: ${picked.name}'),
              Text('Size: ${sizeMiB.toStringAsFixed(1)} MiB'),
              Text('Type: $mimeType'),
              const SizedBox(height: 12),
              Text('Server: $_blossomServer'),
              const SizedBox(height: 12),
              const Text(
                'The upload server will receive this file and your IP '
                'address. The file may also contain identifying metadata. '
                'The resulting URL will be public when you publish the note.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(true),
            icon: const Icon(Icons.cloud_upload_outlined),
            label: const Text('Upload'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _attaching = true);

    try {
      final bytes = await picked.readAsBytes();

      if (!VideoPolicy.acceptsSize(bytes.length)) {
        throw Exception('Video is larger than 25 MiB.');
      }

      final url = await BlossomUpload.upload(
        bytes: bytes,
        filename: picked.name,
        mimeType: mimeType,
        server: _blossomServer,
        identityService: widget.identityService,
        timeout: const Duration(minutes: 2),
      );

      if (!mounted) return;

      _appendMediaUrl(url);
      _showMessage('Video uploaded. URL added to your note.');
    } catch (error) {
      _showMessage(
        'Video upload failed: '
        '${error.toString().replaceFirst('Exception: ', '')}',
      );
    } finally {
      if (mounted) {
        setState(() => _attaching = false);
      }
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  String _mimeFromExtension(String name) {
    final ext = name.toLowerCase().split('.').last;
    return switch (ext) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      _ => 'application/octet-stream',
    };
  }

  Future<void> _publish() async {
    final content = _controller.text.trim();
    if (content.isEmpty) return;

    final hashtagTags = _hashtags.map((t) => <String>['t', t]).toList();

    List<List<String>> tags;
    int kind;

    if (_mode == 'article') {
      final title = _titleController.text.trim();
      if (title.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('An article needs a title.')),
        );
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final slug = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
      kind = 30023;
      tags = [
        ['title', title],
        if (_summaryController.text.trim().isNotEmpty)
          ['summary', _summaryController.text.trim()],
        ['d', '$slug-$now'],
        ['published_at', '$now'],
        ...hashtagTags,
      ];
    } else if (_mode == 'poll') {
      final options = _optionControllers
          .map((c) => c.text.trim())
          .where((label) => label.isNotEmpty)
          .toList();
      if (options.length < 2) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('A poll needs at least 2 options.')),
        );
        return;
      }
      final endsAt = DateTime.now()
              .add(Duration(hours: _pollDurationHours))
              .millisecondsSinceEpoch ~/
          1000;
      kind = _pollKind;
      tags = [
        for (var i = 0; i < options.length; i++) ['option', '$i', options[i]],
        ['polltype', _multipleChoice ? 'multiplechoice' : 'singlechoice'],
        ['endsAt', '$endsAt'],
        ...hashtagTags,
      ];
    } else {
      kind = 1;
      tags = hashtagTags;
    }

    final draftKey = jsonEncode([_mode, kind, content, tags, _powBits]);
    final reuseSigned =
        _cachedSignedEvent != null && _cachedDraftKey == draftKey;

    if (!reuseSigned && kind == 1 && _powBits >= 20) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Mining $_powBits-bit proof of work'),
          content: Text(
              'Mining repeatedly hashes the note until it meets the target. '
              'It is random and depends on your device; 24 bits averages 16 times '
              'as many attempts as 20 bits. It may take many minutes, use battery, '
              'and can time out. Nothing is sent until mining and signing succeed.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Continue')),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }
    setState(() => _publishing = true);

    try {
      final NostrEvent event;
      if (reuseSigned) {
        event = _cachedSignedEvent!;
      } else {
        event = kind == 1 && _powBits > 0
            ? await widget.identityService.signMinedTextNote(
                content: content,
                tags: tags,
                bits: _powBits,
              )
            : await widget.identityService.signEvent(
                kind: kind,
                content: content,
                tags: tags,
              );
        _cachedSignedEvent = event;
        _cachedDraftKey = draftKey;
      }
      if (!mounted) return;
      final results =
          await widget.relayService.publishEvent(event, widget.relays);
      if (!mounted) return;

      final okCount = results.values.where((value) => value == 'ok').length;
      if (okCount > 0) {
        _cachedSignedEvent = null;
        _cachedDraftKey = null;
      }
      // Clear _publishing BEFORE showing the result dialog so the background
      // Publish button never stays stuck spinning behind the modal.
      setState(() => _publishing = false);

      final retryRequested = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            okCount > 0
                ? 'Published to $okCount of ${results.length} relays'
                : 'No relay accepted the note',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final entry in results.entries)
                Text(
                  '${Uri.tryParse(entry.key)?.host ?? entry.key}: '
                  '${entry.value}',
                ),
              if (okCount == 0) ...[
                const SizedBox(height: 12),
                const Text(
                  'The note is already signed and ready. Check your relay '
                  'connection (or Tor circuit) and tap Retry publish.',
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Close'),
            ),
            if (okCount == 0)
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Retry publish'),
              ),
          ],
        ),
      );

      if (!mounted) return;
      if (okCount > 0) {
        Navigator.of(context).pop(true);
      } else if (retryRequested == true) {
        unawaited(_publish());
      }
    } on NotePowException catch (error) {
      if (!mounted) return;
      setState(() => _publishing = false);
      _showMessage(error.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _publishing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not sign or publish. Check your signer (local key, Amber, '
            'or bunker) and relay connection.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final accent = Theme.of(context).colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Create'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed:
              _publishing ? null : () => Navigator.of(context).pop(false),
        ),
        actions: [
          // Beta day-2 #1: preview the note exactly as the feed renders it
          // (remote images stay off in previews — the privacy default).
          IconButton(
            tooltip: _previewing ? 'Back to editing' : 'Preview',
            onPressed: _publishing
                ? null
                : () => setState(() => _previewing = !_previewing),
            icon: Icon(_previewing
                ? Icons.edit_outlined
                : Icons.remove_red_eye_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: ResponsiveCenter(
          maxWidth: MolStrWidths.feedMax,
          child: _previewing
              ? ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                  children: [
                    Text('Preview',
                        style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      'Rendered as the feed will show it. Remote images stay '
                      'hidden until you allow them in Settings.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            NoteText(
                                content: _controller.text, loadImages: false),
                            if (_mode == 'poll') ...[
                              const SizedBox(height: 12),
                              for (final option in _optionControllers
                                  .map((c) => c.text.trim())
                                  .where((s) => s.isNotEmpty))
                                ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(_multipleChoice
                                      ? Icons.check_box_outline_blank
                                      : Icons.radio_button_unchecked),
                                  title: Text(option),
                                ),
                              Text(_multipleChoice
                                  ? 'Multiple choices'
                                  : 'Single choice'),
                              Text(
                                  'Duration: $_pollDurationHours hours from publication'),
                              const Text(
                                  'Preview only — voting begins after publication.'),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                  children: [
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(
                          value: 'note',
                          icon: Icon(Icons.notes),
                          label: Text('Note'),
                        ),
                        ButtonSegment(
                          value: 'poll',
                          icon: Icon(Icons.poll),
                          label: Text('Poll'),
                        ),
                        ButtonSegment(
                          value: 'article',
                          icon: Icon(Icons.article),
                          label: Text('Article'),
                        ),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _publishing
                          ? null
                          : (selection) =>
                              setState(() => _mode = selection.first),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _controller,
                      minLines: 4,
                      maxLines: 10,
                      autofocus: true,
                      enabled: !_publishing,
                      decoration: InputDecoration(
                        hintText: switch (_mode) {
                          'poll' => 'Ask your question…',
                          'article' => 'Write your article in Markdown…',
                          _ => 'What’s happening? #hashtags',
                        },
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: _onControllerChanged,
                    ),
                    if (_mode == 'article') ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: _titleController,
                        enabled: !_publishing,
                        decoration: const InputDecoration(
                          labelText: 'Title',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _summaryController,
                        enabled: !_publishing,
                        maxLines: 2,
                        decoration: const InputDecoration(
                          labelText: 'Summary (optional)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                    if (_hashtags.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final tag in _hashtags)
                            Chip(
                              label: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '#$tag',
                                    style: TextStyle(
                                      color: accent,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if (hashtagBrandMark(tag, size: 16)
                                      case final mark?) ...[
                                    const SizedBox(width: 3),
                                    mark,
                                  ],
                                ],
                              ),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Wrap(
                          spacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            IconButton(
                              tooltip: 'Attach image',
                              onPressed: _publishing || _attaching
                                  ? null
                                  : _attachImage,
                              icon: _attaching
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    )
                                  : const Icon(Icons.attach_file),
                            ),
                            IconButton(
                              tooltip: 'Attach video',
                              onPressed: _publishing || _attaching
                                  ? null
                                  : _attachVideo,
                              icon: const Icon(Icons.video_file_outlined),
                            ),
                            IconButton(
                              tooltip: 'Add emoji',
                              onPressed: _publishing ? null : _insertEmoji,
                              icon: const Icon(Icons.mood_outlined),
                            ),
                            TextButton.icon(
                              onPressed: _publishing ? null : _insertGif,
                              icon: const Icon(Icons.gif_box_outlined),
                              label: const Text('Image URL'),
                            ),
                          ],
                        ),
                        Text(
                          '${_controller.text.length} chars',
                          style: tabularStyle(textTheme.bodySmall),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: TextEditingController(text: _blossomServer),
                      enabled: !_publishing && !_attaching,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: const InputDecoration(
                        labelText: 'Blossom server',
                        hintText: 'https://blossom.primal.net',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (v) => _blossomServer = v.trim(),
                    ),
                    if (_mode == 'poll') ...[
                      const Divider(height: 32),
                      Text('Options', style: textTheme.titleMedium),
                      const SizedBox(height: 8),
                      for (var i = 0; i < _optionControllers.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              Text('${i + 1}.'),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: _optionControllers[i],
                                  enabled: !_publishing,
                                  decoration: InputDecoration(
                                    labelText: 'Option ${i + 1}',
                                    border: const OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              if (_optionControllers.length > 2)
                                IconButton(
                                  tooltip: 'Remove option',
                                  icon: const Icon(Icons.remove_circle_outline),
                                  onPressed: _publishing
                                      ? null
                                      : () => setState(
                                            () => _optionControllers
                                                .removeAt(i)
                                                .dispose(),
                                          ),
                                ),
                            ],
                          ),
                        ),
                      if (_optionControllers.length < 6)
                        OutlinedButton.icon(
                          onPressed: _publishing ? null : _addOption,
                          icon: const Icon(Icons.add),
                          label: const Text('Add option'),
                        ),
                      const SizedBox(height: 12),
                      SwitchListTile(
                        title: const Text('Allow multiple choices'),
                        value: _multipleChoice,
                        onChanged: _publishing
                            ? null
                            : (value) =>
                                setState(() => _multipleChoice = value),
                      ),
                      DropdownButtonFormField<int>(
                        initialValue: _pollDurationHours,
                        decoration: const InputDecoration(
                          labelText: 'Poll duration',
                          border: OutlineInputBorder(),
                        ),
                        items: const [1, 6, 24, 72, 168]
                            .map(
                              (h) => DropdownMenuItem(
                                value: h,
                                child: Text(h < 24 ? '${h}h' : '${h ~/ 24}d'),
                              ),
                            )
                            .toList(),
                        onChanged: _publishing
                            ? null
                            : (value) =>
                                setState(() => _pollDurationHours = value!),
                      ),
                    ],
                    const Divider(height: 32),
                    if (_mode == 'note') ...[
                      Text('Proof of work (optional)',
                          style: textTheme.titleSmall),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          // Beta day-2 #6: extended difficulty ladder. 20/24 bits
                          // can take noticeably longer to mint on older phones.
                          for (final bits in const [0, 8, 12, 16, 20, 24])
                            ChoiceChip(
                              label: Text(bits == 0 ? 'Off' : '$bits bits'),
                              selected: _powBits == bits,
                              onSelected: _publishing
                                  ? null
                                  : (selected) {
                                      if (selected) {
                                        setState(() => _powBits = bits);
                                      }
                                    },
                            ),
                        ],
                      ),
                      if (_powBits >= 20)
                        const Text(
                            'High difficulty can take many minutes and use substantial battery.'),
                      const SizedBox(height: 8),
                    ],
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          'Publishes publicly to: ${widget.relays.join(', ')}\n'
                          'This is irreversible and visible to anyone reading '
                          'these relays.',
                          style: textTheme.bodySmall,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: _publishing || _controller.text.trim().isEmpty
                          ? null
                          : _publish,
                      icon: _publishing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send),
                      label: Text(_publishing ? 'Publishing…' : 'Publish'),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
