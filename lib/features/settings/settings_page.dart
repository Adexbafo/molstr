import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/foundation.dart' show kReleaseMode, kProfileMode;
import 'package:url_launcher/url_launcher.dart';

import '../../core/nostr/identity_service.dart';
import '../../core/nostr/interactions.dart';
import '../../core/nostr/nip19.dart';
import '../../core/nostr/relay_service.dart';
import '../../core/nostr/user_relays.dart';
import '../../core/nostr/account_relay_import.dart';
import 'account_relay_import_dialog.dart';
import '../../core/network/tor_proxy_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import '../../ui/widgets/molstr_avatar.dart';
import '../../ui/theme/app_design_tokens.dart';
import '../../ui/theme/app_theme.dart';
import '../../core/notifications/system_notifier.dart';
import '../profile/user_profile_page.dart';
import '../donate/support_molstr.dart';
import 'export_key_page.dart';
import 'hybrid_backup_page.dart';
import 'moderation_page.dart';
import 'tor_proxy_settings_card.dart';
import 'zap_verification_privacy_notice.dart';
import 'manual_update_card.dart';

/// Public profile supplied by the MolStr developer for private feedback.
const molstrFeedbackNpub =
    'npub1rl4wwdpx49fsxwy8u7j6vsa40jlk0n22j9da5ys5svrqjrmlpy2qggd78y';

Future<String> _installedVersion() async {
  try {
    final info = await PackageInfo.fromPlatform();
    if (info.version.isEmpty) return 'Version unavailable';
    final version = info.buildNumber.isEmpty
        ? info.version
        : '${info.version} (build ${info.buildNumber})';
    final mode = kReleaseMode
        ? 'Release'
        : kProfileMode
            ? 'Profile'
            : 'Debug';
    // Installed metadata, not a compile-time claim about certificate trust.
    return '$version\n$mode · ${info.appName}\n${info.packageName}';
  } catch (_) {
    return 'Version unavailable';
  }
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.preset,
    required this.font,
    this.fontScale = MolStrFontScale.standard,
    required this.onPresetChanged,
    required this.onFontChanged,
    this.onFontScaleChanged,
    required this.relays,
    required this.onAddRelay,
    required this.onRemoveRelay,
    required this.onResetRelays,
    this.onMergeRelays,
    required this.loadImages,
    required this.onLoadImagesChanged,
    required this.onOpenTools,
    required this.onOpenDmRelays,
    required this.identityService,
    required this.relayService,
    required this.torProxyService,
    required this.preferences,
    required this.selectedRelays,
  });

  final MolStrPreset preset;
  final MolStrFont font;
  final MolStrFontScale fontScale;
  final Future<void> Function(MolStrPreset) onPresetChanged;
  final Future<void> Function(MolStrFont) onFontChanged;
  final Future<void> Function(MolStrFontScale)? onFontScaleChanged;
  final List<String> relays;
  final Future<void> Function(String url) onAddRelay;
  final Future<void> Function(String url) onRemoveRelay;
  final Future<void> Function() onResetRelays;
  final Future<int> Function(List<String>)? onMergeRelays;
  final bool loadImages;
  final Future<void> Function(bool) onLoadImagesChanged;
  final VoidCallback? onOpenTools;
  final VoidCallback? onOpenDmRelays;
  final IdentityService identityService;
  final RelayService relayService;
  final TorProxyService torProxyService;
  final SharedPreferences preferences;
  final List<String> selectedRelays;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _GlobalRelaysPage extends StatefulWidget {
  const _GlobalRelaysPage({
    required this.service,
    required this.selectedRelays,
  });

  final UserRelayService service;
  final List<String> selectedRelays;

  @override
  State<_GlobalRelaysPage> createState() => _GlobalRelaysPageState();
}

class _GlobalRelaysPageState extends State<_GlobalRelaysPage> {
  late List<String> _relays;
  final _controller = TextEditingController();

  @override
  void initState() {
    super.initState();
    _relays = List<String>.from(widget.service.loadGlobalRelays());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.service.saveGlobalRelays(_relays);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Global relays saved.')),
    );
  }

  Future<void> _resetDefaults() async {
    final defaults = List<String>.from(UserRelayService.defaultGlobalRelays);
    setState(() => _relays = defaults);
    await widget.service.saveGlobalRelays(defaults);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Global relays reset to defaults.')),
    );
  }

  void _add() {
    final raw = _controller.text.trim();
    if (raw.isEmpty) return;
    try {
      final normalized = RelayService.normalizeRelayUrl(raw);
      setState(() {
        if (!_relays.contains(normalized)) _relays.add(normalized);
        _controller.clear();
      });
    } on FormatException catch (error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Scaffold(
      appBar: AppBar(title: const Text('Global relays')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          ResponsiveCenter(
            maxWidth: MolStrWidths.formMax,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Directory and fallback relays used to discover NIP-65 relay '
                  'lists, author profiles, and Web of Trust follow graphs.',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: tokens.textMuted),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _controller,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: const InputDecoration(
                          labelText: 'Add wss:// relay',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(onPressed: _add, child: const Text('Add')),
                  ],
                ),
                const SizedBox(height: 16),
                if (_relays.isEmpty)
                  const Text('No global relays configured.')
                else
                  for (final relay in _relays)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        child: ListTile(
                          leading: const Icon(Icons.dns_outlined),
                          title: Text(
                            relay,
                            style: tokens.mono.copyWith(
                              color: Theme.of(context).colorScheme.onSurface,
                            ),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () =>
                                setState(() => _relays.remove(relay)),
                          ),
                        ),
                      ),
                    ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _save,
                      icon: const Icon(Icons.save_outlined),
                      label: const Text('Save'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _resetDefaults,
                      icon: const Icon(Icons.restore),
                      label: const Text('Reset to defaults'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PublishOwnRelayListPage extends StatefulWidget {
  const _PublishOwnRelayListPage({
    required this.service,
    required this.selectedRelays,
  });

  final UserRelayService service;
  final List<String> selectedRelays;

  @override
  State<_PublishOwnRelayListPage> createState() =>
      _PublishOwnRelayListPageState();
}

class _PublishOwnRelayListPageState extends State<_PublishOwnRelayListPage> {
  final Set<String> _read = {};
  final Set<String> _write = {};
  bool _publishing = false;

  @override
  void initState() {
    super.initState();
    _read.addAll(widget.selectedRelays);
    _write.addAll(widget.selectedRelays);
  }

  Future<void> _publish() async {
    if (_read.isEmpty && _write.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose at least one relay.')),
      );
      return;
    }

    setState(() => _publishing = true);
    try {
      final results = await widget.service.publishOwnRelayList(
        readRelays: _read.toList(),
        writeRelays: _write.toList(),
        publishRelays: widget.selectedRelays,
      );
      if (!mounted) return;
      final ok = results.values.where((v) => v == 'ok').length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok > 0
                ? 'Relay list published to $ok of ${results.length} relays.'
                : 'No relay accepted the list.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ),
      );
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Scaffold(
      appBar: AppBar(title: const Text('Publish NIP-65 relay list')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        children: [
          ResponsiveCenter(
            maxWidth: MolStrWidths.formMax,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final relay in widget.selectedRelays)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              relay,
                              style: tokens.mono.copyWith(
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                FilterChip(
                                  label: const Text('Read'),
                                  selected: _read.contains(relay),
                                  onSelected: _publishing
                                      ? null
                                      : (value) => setState(() {
                                            if (value) {
                                              _read.add(relay);
                                            } else {
                                              _read.remove(relay);
                                            }
                                          }),
                                ),
                                FilterChip(
                                  label: const Text('Write'),
                                  selected: _write.contains(relay),
                                  onSelected: _publishing
                                      ? null
                                      : (value) => setState(() {
                                            if (value) {
                                              _write.add(relay);
                                            } else {
                                              _write.remove(relay);
                                            }
                                          }),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _publishing ? null : _publish,
                  icon: _publishing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.publish),
                  label: Text(_publishing ? 'Publishing…' : 'Publish'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsPageState extends State<SettingsPage> {
  final _relayController = TextEditingController();
  late final Future<String> _installedVersionFuture;
  String? _versionLabel;

  @override
  void initState() {
    super.initState();
    _installedVersionFuture = _installedVersion().then((value) {
      _versionLabel = value;
      return value;
    });
  }

  @override
  void dispose() {
    _relayController.dispose();
    super.dispose();
  }

  Future<void> _openFeedbackProfile() async {
    final me = await widget.identityService.currentIdentity();
    if (!mounted) return;
    final interactions = InteractionsScope.of(context) ??
        Interactions(
          identityService: widget.identityService,
          relayService: widget.relayService,
          relays: widget.relays,
          preferences: widget.preferences,
          canSign: me != null,
          torProxyService: widget.torProxyService,
        );
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => UserProfilePage(
        pubkey: Nip19.hexFromNpub(molstrFeedbackNpub),
        interactions: interactions,
        loadImages: widget.loadImages,
      ),
    ));
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool clearRelayInput = false,
  }) async {
    try {
      await action();
      if (clearRelayInput) {
        _relayController.clear();
      }
    } on FormatException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save setting on this device.'),
        ),
      );
    }
  }

  bool _syncingRelays = false;

  Future<void> _applyRelayAdditions(List<String> relays, String title) async {
    final merge = widget.onMergeRelays;
    if (merge == null || !mounted) return;
    final additions =
        relays.where((r) => !widget.relays.contains(r)).toSet().toList();
    if (additions.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No new relays to add.')),
      );
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
            child: Text(
          'Add these relays to this device? Existing relays will be kept.\n\n'
          '${additions.join('\n')}\n\n'
          'This changes local connections; it does not publish your list.',
        )),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Add relays')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    final count = await merge(additions);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Added $count relay(s).')),
      );
    }
  }

  Future<void> _syncAccountRelays() async {
    if (_syncingRelays) return;
    setState(() => _syncingRelays = true);
    final generation = widget.identityService.mutationGeneration;
    final routingGeneration = widget.torProxyService.routingGeneration;
    final configured = List<String>.of(widget.relays);
    bool unchanged() =>
        mounted &&
        !widget.identityService.isMutatingCredentials &&
        generation == widget.identityService.mutationGeneration &&
        routingGeneration == widget.torProxyService.routingGeneration &&
        configured.length == widget.relays.length &&
        configured.every(widget.relays.contains);
    try {
      final identity = await widget.identityService.currentIdentity();
      if (identity == null) throw StateError('Connect an account first.');
      if (!unchanged()) {
        throw StateError('Account or routing changed. Try again.');
      }
      final service = UserRelayService(
        relayService: widget.relayService,
        identityService: widget.identityService,
        preferences: widget.preferences,
      );
      final report = await inspectAccountRelayImport(
        service: widget.relayService,
        pubkey: identity.pubkey,
        selected: configured,
        directories: service.loadGlobalRelays(),
      );
      final current = await widget.identityService.currentIdentity();
      if (!unchanged() || current?.pubkey != identity.pubkey) {
        throw StateError(
            'Account, relay settings or routing changed. Try again.');
      }
      if (!mounted) return;
      final additions = report.list == null
          ? <String>[]
          : accountRelayAdditions(report.list!, configured);
      final approved =
          await showAccountRelayImportDialog(context, report, additions);
      if (!approved || !mounted) return;
      final afterApproval = await widget.identityService.currentIdentity();
      if (!unchanged() || afterApproval?.pubkey != identity.pubkey) {
        throw StateError(
            'Account, relay settings or routing changed. Nothing was added.');
      }
      final merge = widget.onMergeRelays;
      if (merge == null) {
        throw StateError('Relay import is unavailable in this view.');
      }
      final count = await merge(additions);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(
                'Added $count relay(s) on this device. Existing relays kept.')),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(error is StateError
                  ? error.message
                  : 'Could not import account relays. No success confirmed.')),
        );
      }
    } finally {
      if (mounted) setState(() => _syncingRelays = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 36),
      children: [
        Text('Appearance', style: textTheme.headlineSmall),
        const SizedBox(height: 6),
        Text(
          'Colors, fonts, and text size are saved on this device only.',
          style: textTheme.bodyMedium?.copyWith(color: tokens.textMuted),
        ),
        const SizedBox(height: 20),
        Text('Color theme', style: textTheme.titleMedium),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final cardWidth = constraints.maxWidth < 360
                ? (constraints.maxWidth - 12) / 2
                : 148.0;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final option in MolStrPreset.values)
                  _PresetPreviewCard(
                    preset: option,
                    font: widget.font,
                    width: cardWidth,
                    selected: widget.preset == option,
                    onTap: () => _run(() => widget.onPresetChanged(option)),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 24),
        Text('Font', style: textTheme.titleMedium),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in MolStrFont.values)
              ChoiceChip(
                label: Text(
                  option.label,
                  style: TextStyle(
                    fontFamily: option.family,
                    fontFamilyFallback: option.fallback,
                  ),
                ),
                selected: widget.font == option,
                onSelected: (_) => _run(() => widget.onFontChanged(option)),
              ),
          ],
        ),
        if (widget.onFontScaleChanged != null) ...[
          const SizedBox(height: 20),
          Text('Text size', style: textTheme.titleMedium),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final scale in MolStrFontScale.values)
                ChoiceChip(
                  label: Text(scale.label),
                  selected: widget.fontScale == scale,
                  onSelected: (_) =>
                      _run(() => widget.onFontScaleChanged!(scale)),
                ),
            ],
          ),
        ],
        const SizedBox(height: 20),
        Text('Appearance preview', style: textTheme.titleMedium),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const MolStrAvatar(
                      name: 'MolStr', picture: null, loadImages: false),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('MolStr community', style: textTheme.titleSmall),
                      Text('Sample note · not published',
                          style: textTheme.bodySmall
                              ?.copyWith(color: tokens.textMuted)),
                    ],
                  )),
                ]),
                const SizedBox(height: 14),
                Text('A little color, a good conversation, and a zap ⚡',
                    style: textTheme.bodyLarge),
                const SizedBox(height: 8),
                Text('#nostr  #molstr',
                    style: textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.primary)),
                const SizedBox(height: 8),
                Text(
                  '${widget.preset.label} · ${widget.font.label} · ${widget.fontScale.label}',
                  style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
                ),
                const SizedBox(height: 14),
                Wrap(spacing: 22, runSpacing: 8, children: [
                  Icon(Icons.chat_bubble_outline,
                      size: 20, color: tokens.textMuted),
                  Icon(Icons.repeat, size: 20, color: tokens.textMuted),
                  Icon(Icons.favorite_border,
                      size: 20, color: tokens.textMuted),
                  Icon(Icons.bolt,
                      size: 20, color: Theme.of(context).colorScheme.primary),
                  Icon(Icons.bookmark_border,
                      size: 20, color: tokens.textMuted),
                ]),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Fonts are bundled with the app. MolStr does not download fonts '
          'while you use it.',
          style: textTheme.bodySmall,
        ),
        const Divider(height: 44),
        Text('Relays', style: textTheme.headlineSmall),
        const SizedBox(height: 6),
        Text(
          'Choose which Nostr relays MolStr contacts. Remote relays must use '
          'encrypted wss:// connections.',
          style: textTheme.bodyMedium?.copyWith(color: tokens.textMuted),
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final narrow = constraints.maxWidth < 360;
            final field = TextField(
              controller: _relayController,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Add relay URL',
                hintText: 'wss://relay.example.com',
              ),
              onSubmitted: (value) => _run(
                () => widget.onAddRelay(value),
                clearRelayInput: true,
              ),
            );
            final button = FilledButton.icon(
              onPressed: () => _run(
                () => widget.onAddRelay(_relayController.text),
                clearRelayInput: true,
              ),
              icon: const Icon(Icons.add),
              label: const Text('Add'),
            );
            if (narrow) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  field,
                  const SizedBox(height: 8),
                  button,
                ],
              );
            }
            return Row(
              children: [
                Expanded(child: field),
                const SizedBox(width: 12),
                button,
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        if (widget.relays.isEmpty)
          const Text('No relays configured.')
        else
          for (final relay in widget.relays)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(
                    relay,
                    style: tokens.mono.copyWith(
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  trailing: IconButton(
                    tooltip: 'Remove relay',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _run(() => widget.onRemoveRelay(relay)),
                  ),
                ),
              ),
            ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => _run(widget.onResetRelays),
            icon: const Icon(Icons.restore),
            label: const Text('Replace with starter relays'),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: widget.onMergeRelays == null
                  ? null
                  : () => _run(
                        () => _applyRelayAdditions(RelayService.defaultRelays,
                            'Update starter relays'),
                      ),
              icon: const Icon(Icons.add_link),
              label: const Text('Update starter relays'),
            ),
            OutlinedButton.icon(
              onPressed: widget.onMergeRelays == null || _syncingRelays
                  ? null
                  : _syncAccountRelays,
              icon: const Icon(Icons.sync),
              label:
                  Text(_syncingRelays ? 'Syncing…' : 'Import account relays'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Update and import add relays without removing yours. Import combines '
          'read and write URLs into this app’s shared relay list. '
          'Replace removes your current list. Publish your NIP-65 list '
          'separately to share it with other devices.',
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 24),
        Text('Global relays', style: textTheme.titleLarge),
        const SizedBox(height: 6),
        Text(
          'Fallback relays used when a specific user has not published a '
          'NIP-65 relay list. Edit here; they are not used for your own '
          'live subscriptions.',
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 10),
        Card(
          child: ListTile(
            leading: const Icon(Icons.public_outlined),
            title: const Text('Edit global relays'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _GlobalRelaysPage(
                    service: UserRelayService(
                      relayService: widget.relayService,
                      identityService: widget.identityService,
                      preferences: widget.preferences,
                    ),
                    selectedRelays: widget.selectedRelays,
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.cloud_upload_outlined),
            title: const Text('Publish NIP-65 relay list'),
            subtitle: const Text(
              'Lets other clients know where to send you events and where '
              'you publish.',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _PublishOwnRelayListPage(
                    service: UserRelayService(
                      relayService: widget.relayService,
                      identityService: widget.identityService,
                      preferences: widget.preferences,
                    ),
                    selectedRelays: widget.selectedRelays,
                  ),
                ),
              );
            },
          ),
        ),
        const Divider(height: 44),
        Text('Diagnostics', style: textTheme.headlineSmall),
        const SizedBox(height: 12),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.enhanced_encryption_outlined),
                title: const Text('Hybrid encrypted backup'),
                subtitle: const Text(
                    'Experimental offline local-key backup and recovery test'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) =>
                      HybridBackupPage(identityService: widget.identityService),
                )),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.vpn_key_outlined),
                title: const Text('Export private key'),
                subtitle:
                    const Text('Show your nsec once, with screenshot guard'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ExportKeyPage(
                        identityService: widget.identityService,
                      ),
                    ),
                  );
                },
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.build_circle_outlined),
                title: const Text('Tools & Storage Diagnostics'),
                subtitle: const Text(
                    'Manage image/NIP-05 caches and test relay response speeds'),
                trailing: const Icon(Icons.chevron_right),
                onTap: widget.onOpenTools,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.mail_outline),
                title: const Text('DM relays (NIP-17)'),
                subtitle: const Text(
                  'Choose where others send your private messages',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: widget.onOpenDmRelays,
              ),
            ],
          ),
        ),
        const Divider(height: 44),
        Text('Notifications', style: textTheme.headlineSmall),
        const SizedBox(height: 10),
        _SettingsToggleCard(
          value: SystemNotifier.enabled,
          onChanged: SystemNotifier.isSupported
              ? (value) => _run(() async {
                    setState(() => SystemNotifier.enabled = value);
                    await widget.preferences.setBool(
                      'notifications.systemEnabled',
                      value,
                    );
                  })
              : null,
          title: 'System notifications',
          subtitle: SystemNotifier.isSupported
              ? 'Shows a system notification when new mentions, reactions, '
                  'reposts, or messages arrive while MolStr is running. Zap '
                  'notifications remain disabled.'
              : 'Not supported on this platform.',
        ),
        const SizedBox(height: 24),
        ListTile(
          leading: const Icon(Icons.block),
          title: const Text('Muted & blocked'),
          subtitle:
              const Text('Manage muted users, notes and local user blocks'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ModerationPage(
              interactions: InteractionsScope.of(context) ??
                  Interactions(
                    identityService: widget.identityService,
                    relayService: widget.relayService,
                    relays: widget.relays,
                    preferences: widget.preferences,
                    canSign: true,
                  ),
            ),
          )),
        ),
        Text('Privacy', style: textTheme.headlineSmall),
        const SizedBox(height: 10),
        _SettingsToggleCard(
          value: widget.loadImages,
          onChanged: (value) => _run(() => widget.onLoadImagesChanged(value)),
          title: 'Load remote images',
          subtitle:
              'Avatars, banners and note images are fetched from the hosts '
              'storing them. They will see your IP address.',
        ),
        const SizedBox(height: 12),
        const ZapVerificationPrivacyNotice(),
        const SizedBox(height: 12),
        TorProxySettingsCard(service: widget.torProxyService),
        const Divider(height: 44),
        Text('Help & About', style: textTheme.headlineSmall),
        const SizedBox(height: 12),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('Version'),
                subtitle: FutureBuilder<String>(
                  future: _installedVersionFuture,
                  builder: (_, snapshot) =>
                      Text(snapshot.data ?? 'Checking installed version…'),
                ),
              ),
              const Divider(height: 1),
              ManualUpdateCard(routing: widget.torProxyService),
              const Divider(height: 1),
              const ListTile(
                leading: Icon(Icons.people_outline),
                title: Text('Contributors'),
                subtitle: Text('Adexbafo\nMolStr Agent Mode'),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.feedback_outlined),
                title: const Text('Private feedback'),
                subtitle: const Text('Open the MolStr profile and tap Message'),
                onTap: _openFeedbackProfile,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.code),
                title: const Text('Source code'),
                subtitle: const Text('View MolStr on GitHub'),
                onTap: () => launchUrl(
                  Uri.parse('https://github.com/Adexbafo/molstr'),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: const Text('Report a problem'),
                subtitle: const Text('Open the GitHub issue tracker'),
                onTap: () => launchUrl(
                  Uri.parse('https://github.com/Adexbafo/molstr/issues'),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.description_outlined),
                title: const Text('Licence'),
                subtitle: const Text('MIT — free and open source'),
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('MolStr MIT licence'),
                    content: SizedBox(
                      width: 560,
                      child: FutureBuilder<String>(
                        future: rootBundle.loadString('LICENSE.md'),
                        builder: (context, snapshot) {
                          if (snapshot.hasError) {
                            return const Text(
                                'Licence text could not be loaded. See LICENSE.md in the MolStr repository.');
                          }
                          if (!snapshot.hasData) {
                            return const Center(
                                child: CircularProgressIndicator());
                          }
                          return SingleChildScrollView(
                              child: SelectableText(snapshot.data!));
                        },
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Close'),
                      )
                    ],
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.article_outlined),
                title: const Text('Third-party licences'),
                subtitle: const Text('Open-source package licences'),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'MolStr',
                  applicationVersion: _versionLabel,
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.favorite_outline),
                title: const Text('Support MolStr'),
                subtitle: const Text('Lightning and Monero donation info'),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SupportMolStrPage(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Unconstrained toggle card that allows full multi-line subtitle expansion
/// without vertical clipping at any viewport width or font scale.
class _SettingsToggleCard extends StatelessWidget {
  const _SettingsToggleCard({
    required this.value,
    required this.onChanged,
    required this.title,
    required this.subtitle,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final tokens = context.tokens;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: textTheme.bodySmall?.copyWith(
                        color: tokens.textMuted,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch.adaptive(
                value: value,
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Live preview card for a color theme preset: renders the real theme
/// function with the currently selected font, so what you see is exactly
/// what the app will look like after switching.
class _PresetPreviewCard extends StatelessWidget {
  const _PresetPreviewCard({
    required this.preset,
    required this.font,
    required this.width,
    required this.selected,
    required this.onTap,
  });

  final MolStrPreset preset;
  final MolStrFont font;
  final double width;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final outerTokens = context.tokens;
    // 'Follow system' previews the currently active OS mode.
    final effective = MolStrTheme.resolvePreset(
      preset,
      MediaQuery.platformBrightnessOf(context),
    );
    return Theme(
      data: MolStrTheme.forPreset(effective, font),
      child: Builder(
        builder: (previewContext) {
          final tokens = previewContext.tokens;
          final textTheme = Theme.of(previewContext).textTheme;
          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Container(
              width: width,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: selected
                      ? tokens.accentPrimary
                      : outerTokens.borderSubtle,
                  width: selected ? 2 : 1,
                ),
                color: tokens.surfaceBase,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: tokens.borderSubtle),
                      color: tokens.surfaceCard,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Aa',
                          style: textTheme.titleLarge,
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 12,
                              color: tokens.statusSecure,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'npub1…',
                                overflow: TextOverflow.ellipsis,
                                style: tokens.mono.copyWith(
                                  fontSize: 10.5,
                                  color: tokens.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        if (preset == MolStrPreset.system)
                          SizedBox(
                            width: 44,
                            height: 8,
                            child: Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: MolStrBrand.swatchLight,
                                      borderRadius:
                                          const BorderRadius.horizontal(
                                        left: Radius.circular(4),
                                      ),
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: MolStrBrand.bannerBottom,
                                      borderRadius:
                                          const BorderRadius.horizontal(
                                        right: Radius.circular(4),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        else
                          Container(
                            width: 44,
                            height: 8,
                            decoration: BoxDecoration(
                              color: tokens.accentPrimary,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (selected)
                        Icon(
                          Icons.check_circle,
                          size: 14,
                          color: tokens.accentPrimary,
                        ),
                      if (selected) const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          preset.label,
                          style: textTheme.labelMedium,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
