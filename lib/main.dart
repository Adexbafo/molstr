import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/navigation/molstr_tab.dart';
import 'core/app_build_identity.dart';
import 'ui/widgets/build_identity_scope.dart';
import 'core/notifications/system_notifier.dart';
import 'core/nostr/feed_curation.dart';
import 'core/nostr/identity_service.dart';
import 'core/nostr/interactions.dart';
import 'core/nostr/relay_service.dart';
import 'core/nostr/unread_inbox.dart';
import 'core/network/tor_proxy_service.dart';
import 'features/composer/note_composer_page.dart';
import 'features/games/games_page.dart';
import 'features/home/home_feed_page.dart';
import 'features/messages/messages_page.dart';
import 'features/notifications/notifications_page.dart';
import 'features/onboarding/getting_started_page.dart';
import 'features/onboarding/onboarding_page.dart';
import 'features/profile/profile_page.dart';
import 'features/settings/dm_relays_page.dart';
import 'features/settings/settings_page.dart';
import 'features/tools/tools_page.dart';
import 'features/wallet/wallet_page.dart';
import 'ui/shell/adaptive_shell.dart';
import 'ui/theme/app_theme.dart';
import 'ui/theme/system_font_resolver.dart';
import 'ui/widgets/account_switcher_sheet.dart';
import 'features/discover/discover_page.dart';

const _themeKey = 'appearance.theme';
const _fontKey = 'appearance.font';
const _fontScaleKey = 'appearance.fontScale';
const _imagesKey = 'privacy.loadImages';
const _introDoneKey = 'onboarding.introDone';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = await SharedPreferences.getInstance();
  final torProxyService = TorProxyService(preferences: preferences)..install();
  runApp(
    ProviderScope(
      child: MolStrApp(
        preferences: preferences,
        torProxyService: torProxyService,
      ),
    ),
  );
}

T _readEnum<T extends Enum>(List<T> values, String? name, T fallback) {
  for (final v in values) {
    if (v.name == name) {
      return v;
    }
  }
  return fallback;
}

class MolStrApp extends StatefulWidget {
  const MolStrApp({
    super.key,
    required this.preferences,
    required this.torProxyService,
    @visibleForTesting this.relayServiceOverride,
    @visibleForTesting this.identityServiceOverride,
  });

  final SharedPreferences preferences;
  final TorProxyService torProxyService;
  @visibleForTesting
  final RelayService? relayServiceOverride;
  @visibleForTesting
  final IdentityService? identityServiceOverride;

  @override
  State<MolStrApp> createState() => _MolStrAppState();
}

class _MolStrAppState extends State<MolStrApp> {
  final GlobalKey<_MolStrShellState> _shellKey = GlobalKey<_MolStrShellState>();
  late final RelayService _relayService;
  late bool _introDone;
  late MolStrPreset _preset;
  late MolStrFont _font;
  late MolStrFontScale _fontScale;
  late bool _loadImages;
  late List<String> _relays;

  @override
  void initState() {
    super.initState();
    _relayService = widget.relayServiceOverride ??
        RelayService(preferences: widget.preferences);
    // Beta day-2 request: fresh installs follow the OS light/dark theme;
    // existing users keep their saved choice.
    _preset = _readEnum(
      MolStrPreset.values,
      widget.preferences.getString(_themeKey),
      MolStrPreset.system,
    );
    SystemNotifier.enabled =
        widget.preferences.getBool('notifications.systemEnabled') ?? true;
    // Route message-only alerts to Messages, not an unrelated empty list.
    SystemNotifier.onNotificationTap = (destination) {
      if (mounted) _shellKey.currentState?._selectTab(destination.index);
    };
    unawaited(SystemNotifier.ensureInitialized());
    // Rebuild when the OS theme changes so 'Follow system' is live.
    WidgetsBinding.instance.platformDispatcher.onPlatformBrightnessChanged =
        () {
      if (mounted) setState(() {});
    };
    _font = _readEnum(
      MolStrFont.values,
      widget.preferences.getString(_fontKey),
      MolStrFont.system,
    );
    _fontScale = _readEnum(
      MolStrFontScale.values,
      widget.preferences.getString(_fontScaleKey),
      MolStrFontScale.standard,
    );
    _loadImages = widget.preferences.getBool(_imagesKey) ?? false;
    _introDone = widget.preferences.getBool(_introDoneKey) ?? false;
    _relays = _relayService.loadRelays();
    unawaited(_detectSystemFont());
  }

  Future<void> _detectSystemFont() async {
    final family = await SystemFontResolver.detect();
    if (family == MolStrTheme.detectedSystemFontFamily) {
      return;
    }
    MolStrTheme.detectedSystemFontFamily = family;
    if (mounted && _font == MolStrFont.system) {
      setState(() {});
    }
  }

  /// First-run intro finished: never show it again on this device.
  /// Non-critical preference — a failed write only means the intro shows
  /// once more, so it must not throw.
  void _finishIntro() {
    setState(() => _introDone = true);
    widget.preferences.setBool(_introDoneKey, true);
  }

  Future<void> _savePreference(String key, String value) async {
    final saved = await widget.preferences.setString(key, value);
    if (!saved) {
      throw StateError('Could not save $key');
    }
  }

  Future<void> _changePreset(MolStrPreset p) async {
    setState(() => _preset = p);
    await _savePreference(_themeKey, p.name);
  }

  Future<void> _changeFont(MolStrFont f) async {
    setState(() => _font = f);
    await _savePreference(_fontKey, f.name);
    if (f == MolStrFont.system) await _detectSystemFont();
  }

  Future<void> _changeFontScale(MolStrFontScale s) async {
    setState(() => _fontScale = s);
    await _savePreference(_fontScaleKey, s.name);
  }

  Future<void> _changeLoadImages(bool value) async {
    setState(() => _loadImages = value);
    await widget.preferences.setBool(_imagesKey, value);
  }

  Future<void> _addRelay(String rawUrl) async {
    final normalized = RelayService.normalizeRelayUrl(rawUrl);
    if (_relays.contains(normalized)) {
      throw const FormatException('Relay is already in your list.');
    }
    final next = [..._relays, normalized];
    setState(() => _relays = next);
    await _relayService.saveRelays(next);
    _shellKey.currentState?._refreshAfterAction();
  }

  Future<void> _removeRelay(String url) async {
    final next = _relays.where((r) => r != url).toList();
    setState(() => _relays = next);
    await _relayService.saveRelays(next);
    _shellKey.currentState?._refreshAfterAction();
  }

  Future<int> _mergeRelays(List<String> candidates) async {
    final next = List<String>.of(_relays);
    for (final candidate in candidates) {
      final relay = RelayService.normalizeRelayUrl(candidate);
      if (!next.contains(relay)) next.add(relay);
    }
    final added = next.length - _relays.length;
    if (added == 0) return 0;
    await _relayService.saveRelays(next);
    if (mounted) {
      setState(() => _relays = next);
      _shellKey.currentState?._refreshAfterAction();
    }
    return added;
  }

  Future<void> _resetRelays() async {
    final next = List<String>.from(RelayService.defaultRelays);
    setState(() => _relays = next);
    await _relayService.saveRelays(next);
    _shellKey.currentState?._refreshAfterAction();
  }

  Widget _buildShell() => MolStrShell(
        key: _shellKey,
        preset: _preset,
        font: _font,
        fontScale: _fontScale,
        loadImages: _loadImages,
        onPresetChanged: _changePreset,
        onFontChanged: _changeFont,
        onFontScaleChanged: _changeFontScale,
        onLoadImagesChanged: _changeLoadImages,
        relays: _relays,
        relayService: _relayService,
        onAddRelay: _addRelay,
        onRemoveRelay: _removeRelay,
        onResetRelays: _resetRelays,
        onMergeRelays: _mergeRelays,
        preferences: widget.preferences,
        torProxyService: widget.torProxyService,
        identityServiceOverride: widget.identityServiceOverride,
      );

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: AppBuildIdentity.current().displayName,
        debugShowCheckedModeBanner: false,
        theme: MolStrTheme.forPreset(
          MolStrTheme.resolvePreset(
            _preset,
            MediaQuery.platformBrightnessOf(context),
          ),
          _font,
        ),
        builder: (context, child) {
          // Combine OS accessibility scaling with the user's in-app font
          // size choice while keeping bounds layout-safe across viewports.
          final osScale =
              MediaQuery.textScalerOf(context).scale(1.0).clamp(0.85, 1.25);
          final effectiveScale =
              (osScale * _fontScale.factor).clamp(0.85, 1.35);
          return BuildIdentityFrame(
            identity: AppBuildIdentity.current(),
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(effectiveScale),
              ),
              child: child!,
            ),
          );
        },
        home: _introDone
            ? _buildShell()
            : GettingStartedPage(onFinished: _finishIntro),
      );
}

class MolStrShell extends StatefulWidget {
  const MolStrShell({
    super.key,
    required this.preset,
    required this.font,
    required this.fontScale,
    required this.loadImages,
    required this.onPresetChanged,
    required this.onFontChanged,
    required this.onFontScaleChanged,
    required this.onLoadImagesChanged,
    required this.relays,
    required this.relayService,
    required this.onAddRelay,
    required this.onRemoveRelay,
    required this.onResetRelays,
    required this.onMergeRelays,
    required this.preferences,
    required this.torProxyService,
    @visibleForTesting this.identityServiceOverride,
  });

  final MolStrPreset preset;
  final MolStrFont font;
  final MolStrFontScale fontScale;
  final bool loadImages;
  final Future<void> Function(MolStrPreset) onPresetChanged;
  final Future<void> Function(MolStrFont) onFontChanged;
  final Future<void> Function(MolStrFontScale) onFontScaleChanged;
  final Future<void> Function(bool) onLoadImagesChanged;
  final List<String> relays;
  final RelayService relayService;
  final Future<void> Function(String url) onAddRelay;
  final Future<void> Function(String url) onRemoveRelay;
  final Future<void> Function() onResetRelays;
  final Future<int> Function(List<String>) onMergeRelays;
  final SharedPreferences preferences;
  final TorProxyService torProxyService;
  @visibleForTesting
  final IdentityService? identityServiceOverride;

  @override
  State<MolStrShell> createState() => _MolStrShellState();
}

class _MolStrShellState extends State<MolStrShell> {
  late final IdentityService _identityService;

  int _index = 0;
  // Bottom-bar highlight: last primary tab shown (Games/Settings don't
  // occupy the bar, see MolStrTab.primary).
  int _barIndex = 0;
  int _feedRefreshToken = 0;
  bool _homeConnectionRequested = false;
  int _profileRefreshToken = 0;
  Identity? _identity;
  WebOfTrustSnapshot? _wotSnapshot;
  String _wotStatus = 'none';
  int _wotGeneration = 0;
  bool _identityLoading = true;
  int _identityLoadGeneration = 0;
  String? _identityError;
  GlobalKey<MessagesPageState> _messagesKey = GlobalKey<MessagesPageState>();

  @override
  void initState() {
    super.initState();
    _identityService = widget.identityServiceOverride ?? IdentityService();
    UnreadInbox.instance.addListener(_handleUnread);
    UnreadInbox.instance.activeDestination = _index;
    _loadIdentity();
  }

  @override
  void dispose() {
    UnreadInbox.instance.removeListener(_handleUnread);
    _actionRefreshTimer?.cancel();
    super.dispose();
  }

  int _notifiedNotifications = 0;
  int _notifiedMessages = 0;

  void _handleUnread() {
    if (mounted) {
      setState(() {});
    }
    _maybeSystemNotify();
  }

  /// OS notification when unread counters GROW while the relevant tab is
  /// not on screen (beta day-2 request). Pure delta logic lives in
  /// [decideSystemNotification] and is unit-tested.
  Future<void> _maybeSystemNotify() async {
    final me = _identity?.pubkey;
    if (me == null) return;
    final decision = decideSystemNotification(
      notifications: UnreadInbox.instance.notifications(me),
      messages: UnreadInbox.instance.messages(me),
      lastNotifiedNotifications: _notifiedNotifications,
      lastNotifiedMessages: _notifiedMessages,
      activeDestinationIndex: _index,
      notificationsTabIndex: MolStrTab.notifications.index,
      messagesTabIndex: MolStrTab.messages.index,
      enabled: SystemNotifier.enabled && SystemNotifier.isSupported,
    );
    if (decision == null) return;
    _notifiedNotifications = UnreadInbox.instance.notifications(me);
    _notifiedMessages = UnreadInbox.instance.messages(me);
    await SystemNotifier.showUnread(
      notifications: decision.notifications,
      messages: decision.messages,
    );
  }

  DateTime? _lastActionRefresh;
  Timer? _actionRefreshTimer;
  bool _pendingProfileRefresh = false;
  bool _pendingFeedRefresh = false;

  // User-driven only. Coalesce bursts into one trailing refresh; manual
  // refresh remains available immediately.
  void _refreshAfterAction(
      {bool refreshProfile = true, bool refreshFeed = true}) {
    if (!mounted) return;
    _pendingProfileRefresh |= refreshProfile;
    _pendingFeedRefresh |= refreshFeed && _homeConnectionRequested;
    final now = DateTime.now();
    final last = _lastActionRefresh;
    final wait = last == null
        ? Duration.zero
        : const Duration(seconds: 30) - now.difference(last);
    if (wait > Duration.zero) {
      _actionRefreshTimer ??= Timer(wait, () {
        _actionRefreshTimer = null;
        _runActionRefresh();
      });
    } else {
      _actionRefreshTimer?.cancel();
      _actionRefreshTimer = null;
      _runActionRefresh();
    }
  }

  void _runActionRefresh() {
    if (!mounted) return;
    final refreshProfile = _pendingProfileRefresh;
    final refreshFeed = _pendingFeedRefresh;
    _pendingProfileRefresh = false;
    _pendingFeedRefresh = false;
    _lastActionRefresh = DateTime.now();
    setState(() {
      if (refreshFeed) _feedRefreshToken++;
      if (refreshProfile) _profileRefreshToken++;
    });
  }

  void _selectTab(int index) {
    final tab = MolStrTab.values[index];
    if (MolStrTab.primary.contains(tab)) {
      _barIndex = MolStrTab.primary.indexOf(tab);
    }
    setState(() => _index = index);
    UnreadInbox.instance.activeDestination = index;

    final me = _identity?.pubkey;
    if (me == null) {
      return;
    }

    if (index == MolStrTab.notifications.index) {
      UnreadInbox.instance.clearNotifications(me);
    }
    if (index == MolStrTab.messages.index) {
      UnreadInbox.instance.clearMessages(me);
    }
  }

  int _unreadFor(int index) {
    final me = _identity?.pubkey;
    if (me == null) {
      return 0;
    }
    if (index == MolStrTab.notifications.index) {
      return UnreadInbox.instance.notifications(me);
    }
    if (index == MolStrTab.messages.index) {
      return UnreadInbox.instance.messages(me);
    }
    return 0;
  }

  void _openTools() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ToolsPage(
          identityService: _identityService,
          relayService: widget.relayService,
          relays: widget.relays,
          preferences: widget.preferences,
        ),
      ),
    );
  }

  void _openDmRelays() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DmRelaysPage(
          identityService: _identityService,
          relayService: widget.relayService,
          selectedRelays: widget.relays,
        ),
      ),
    );
  }

  void _markHomeConnected() {
    // Home requires an explicit connection request on each cold start.
    _homeConnectionRequested = true;
  }

  void _updateWotSnapshot(WebOfTrustSnapshot snapshot) {
    if (!mounted) return;
    if (_identity?.pubkey.toLowerCase() != snapshot.viewerPubkey) return;
    setState(() {
      _wotSnapshot = snapshot;
      _wotStatus = 'loaded';
    });
  }

  Future<void> _syncWotFor(String pubkey) async {
    final generation = ++_wotGeneration;
    try {
      final loaded = await loadWebOfTrustSnapshot(
        relayService: widget.relayService,
        viewer: pubkey,
        relays: widget.relays,
        preferences: widget.preferences,
        includeDirectoryRelays: true,
      );
      if (!mounted || generation != _wotGeneration || loaded == null) return;
      if (_identity?.pubkey.toLowerCase() != loaded.viewerPubkey) return;
      setState(() {
        _wotSnapshot = loaded;
        _wotStatus = 'loaded';
      });
    } catch (_) {}
  }

  Future<void> _loadIdentity() async {
    final generation = ++_identityLoadGeneration;
    setState(() {
      // UI account lifetime: retire the previous Messages element.
      // A loading placeholder must not retain another account's rows or callbacks.
      _messagesKey = GlobalKey<MessagesPageState>();
      _identityLoading = true;
      _identityError = null;
    });

    try {
      final identity = await _identityService.currentIdentity();
      if (!mounted || generation != _identityLoadGeneration) {
        return;
      }
      final cachedWot = identity != null
          ? WebOfTrustSnapshot.loadFromPreferences(
              widget.preferences,
              identity.pubkey,
            )
          : null;
      setState(() {
        // Activate a fresh page after the account read, even for a same-account reload.
        // External signer pages still wait for explicit Load messages consent.
        _messagesKey = GlobalKey<MessagesPageState>();
        _identity = identity;
        _wotSnapshot = cachedWot;
        _wotStatus = cachedWot == null ? 'none' : 'cached';
        _identityLoading = false;
      });
      UnreadInbox.instance.activeDestination = _index;
      if (identity != null) {
        unawaited(_syncWotFor(identity.pubkey));
      }
    } catch (_) {
      if (!mounted || generation != _identityLoadGeneration) {
        return;
      }
      setState(() {
        _identity = null;
        _wotSnapshot = null;
        _wotStatus = 'none';
        _identityLoading = false;
        _identityError = 'Could not read identity from secure storage.';
      });
    }
  }

  Future<void> _accountsChanged() async {
    await _loadIdentity();
    if (mounted) _refreshAfterAction();
  }

  Future<void> _openOnboarding() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const OnboardingPage(),
      ),
    );

    if (!mounted) {
      return;
    }
    if (saved == true) {
      await _loadIdentity();
      if (mounted) _refreshAfterAction();
    }
  }

  Future<void> _openComposer() async {
    final published = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => NoteComposerPage(
          identityService: _identityService,
          relayService: widget.relayService,
          relays: widget.relays,
        ),
      ),
    );

    if (published == true && mounted) {
      _refreshAfterAction();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Published.')),
      );
    }
  }

  Future<void> _removeIdentity() async {
    final identity = _identity;
    final isBunker = identity?.type == IdentityType.bunker;
    final isLocalKey = identity?.type == IdentityType.localKey;
    final title = isBunker
        ? 'Disconnect remote signer?'
        : isLocalKey
            ? 'Remove local key?'
            : 'Remove account?';
    final message = isBunker
        ? 'This removes the bunker connection from this device. You may also '
            'need to revoke MolStr in your signer app.'
        : isLocalKey
            ? 'This removes the stored private key from this device. '
                'Make sure you have a backup before continuing.'
            : 'This removes the Amber account reference from this device. '
                'Your key remains in Amber.';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );

    if (confirmed != true) {
      return;
    }

    try {
      await _identityService.deleteIdentity();
      await _loadIdentity();
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isBunker
                ? 'Remote signer disconnected from this device.'
                : isLocalKey
                    ? 'Local key removed.'
                    : 'Amber account removed from this device.',
          ),
        ),
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not remove the local key.')),
      );
    }
  }

  Widget _profilePage() {
    if (_identityLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 10),
            Text('Loading identity'),
          ],
        ),
      );
    }
    if (_identityError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_identityError!),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _loadIdentity,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    final identity = _identity;
    if (identity == null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.person_outline,
                  size: 56,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  'No Nostr identity connected',
                  style: Theme.of(context).textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Chip(
                  avatar: const Icon(Icons.person_off_outlined, size: 16),
                  label: const Text('Signed out'),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _openOnboarding,
                  icon: const Icon(Icons.key_outlined),
                  label: const Text('Get started'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => showAccountSwitcherSheet(
                    context: context,
                    identityService: _identityService,
                    activeIdentity: null,
                    onRefresh: _accountsChanged,
                    relayService: widget.relayService,
                    loadImages: widget.loadImages,
                    relays: widget.relays,
                  ),
                  icon: const Icon(Icons.switch_account),
                  label: const Text('Switch / Manage Accounts'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final syncPending = _actionRefreshTimer != null ||
        _pendingProfileRefresh ||
        _pendingFeedRefresh;
    return Stack(
      fit: StackFit.expand,
      children: [
        ProfilePage(
          key: ValueKey(identity.pubkey),
          identity: identity,
          identityService: _identityService,
          relayService: widget.relayService,
          relays: widget.relays,
          loadImages: widget.loadImages,
          onRemoveIdentity: _removeIdentity,
          onAccountsChanged: _accountsChanged,
          refreshToken: _profileRefreshToken,
          onProfileChanged: () => _refreshAfterAction(refreshProfile: false),
        ),
        Positioned(
          top: 8,
          left: 12,
          child: IgnorePointer(
            child: Chip(
              avatar: const Icon(Icons.badge_outlined, size: 16),
              label: Text(
                switch (identity.type) {
                  IdentityType.localKey => 'Local',
                  IdentityType.amber => 'Amber',
                  IdentityType.bunker => 'Bunker',
                },
              ),
            ),
          ),
        ),
        Positioned(
          top: 8,
          right: 12,
          child: IgnorePointer(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: syncPending
                  ? Container(
                      key: const ValueKey('syncing'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Theme.of(context).dividerColor,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 6),
                          Text('Sync queued'),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('idle')),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final interactions = Interactions(
      identityService: _identityService,
      relayService: widget.relayService,
      relays: widget.relays,
      preferences: widget.preferences,
      canSign: _identity != null,
      torProxyService: widget.torProxyService,
      wotSnapshot: _wotSnapshot,
      moderationViewer: (
        pubkey: _identity?.pubkey,
        loading: _identityLoading,
        generation: _identityService.mutationGeneration,
      ),
      onWotUpdated: _updateWotSnapshot,
      // Reaction controls update locally. Do not reload Home OR Profile for
      // every like/repost/reply; that rebuild can move the note being read.
      // Composer publication and explicit refresh retain their own paths.
    );

    // Children are ordered exactly like MolStrTab.values.
    final pages = IndexedStack(
      index: _index,
      children: [
        HomeFeedPage(
          key: ValueKey(('home', _identity?.pubkey)),
          relays: widget.relays,
          relayService: widget.relayService,
          onOpenRelaySettings: () => _selectTab(MolStrTab.settings.index),
          loadImages: widget.loadImages,
          refreshToken: _feedRefreshToken,
          viewerPubkey: _identity?.pubkey,
          onConnected: _markHomeConnected,
        ),
        DiscoverPage(
          active: _index == MolStrTab.discover.index,
          key: ValueKey(('discover', widget.relays.join('\n'))),
          relayService: widget.relayService,
          relays: widget.relays,
          loadImages: widget.loadImages,
          viewerPubkey: _identity?.pubkey,
        ),
        MessagesPage(
          key: _messagesKey,
          identityService: _identityService,
          relayService: widget.relayService,
          relays: widget.relays,
          pubkey: _identityLoading ? null : _identity?.pubkey,
          identityType: _identityLoading ? null : _identity?.type,
          loadImages: widget.loadImages,
        ),
        NotificationsPage(
          active: _index == MolStrTab.notifications.index,
          key: ValueKey(_identity?.pubkey ?? 'signed-out'),
          relayService: widget.relayService,
          relays: widget.relays,
          pubkey: _identity?.pubkey,
          loadImages: widget.loadImages,
        ),
        _profilePage(),
        WalletPage(
          key: ValueKey(_identity?.pubkey ?? 'signed-out'),
          identityService: _identityService,
          relayService: widget.relayService,
          relays: widget.relays,
        ),
        GamesPage(
          key: ValueKey(('games', _identity?.pubkey, widget.relays.join('\n'))),
          identityService: _identityService,
          relayService: widget.relayService,
          relays: widget.relays,
          preferences: widget.preferences,
          loadImages: widget.loadImages,
          torProxyService: widget.torProxyService,
        ),
        SettingsPage(
          preset: widget.preset,
          font: widget.font,
          fontScale: widget.fontScale,
          onPresetChanged: widget.onPresetChanged,
          onFontChanged: widget.onFontChanged,
          onFontScaleChanged: widget.onFontScaleChanged,
          loadImages: widget.loadImages,
          onLoadImagesChanged: widget.onLoadImagesChanged,
          relays: widget.relays,
          onAddRelay: widget.onAddRelay,
          onRemoveRelay: widget.onRemoveRelay,
          onResetRelays: widget.onResetRelays,
          onMergeRelays: widget.onMergeRelays,
          onOpenTools: _openTools,
          onOpenDmRelays: _openDmRelays,
          identityService: _identityService,
          relayService: widget.relayService,
          torProxyService: widget.torProxyService,
          preferences: widget.preferences,
          selectedRelays: widget.relays,
        ),
      ],
    );

    return InteractionsScope(
      interactions: interactions,
      child: AdaptiveShell(
        labels: molstrTabLabels,
        icons: molstrTabIcons,
        unreadCounts: [
          for (var i = 0; i < molstrTabLabels.length; i++) _unreadFor(i),
        ],
        currentIndex: _index,
        bottomNavSelectedIndex: _barIndex,
        onDestinationSelected: _selectTab,
        body: pages,
        torEnabled: widget.torProxyService.config.enabled,
        routing: widget.torProxyService,
        relays: widget.relays,
        onOpenRelaySettings: () => _selectTab(MolStrTab.settings.index),
        onCompose: _openComposer,
        onNewMessage: () =>
            unawaited(_messagesKey.currentState?.startNewMessage()),
        messagesFloatingActionButton: _index == MolStrTab.messages.index
            ? FloatingActionButton(
                tooltip: 'New message',
                shape: const CircleBorder(),
                onPressed: () =>
                    unawaited(_messagesKey.currentState?.startNewMessage()),
                child: const Icon(Icons.edit_outlined),
              )
            : null,
        floatingActionButton: _index == MolStrTab.home.index
            ? FloatingActionButton(
                tooltip: 'Create note',
                shape: const CircleBorder(),
                onPressed: _openComposer,
                child: const Icon(Icons.add),
              )
            : null,
        preferences: widget.preferences,
        onRemoveRelay: widget.onRemoveRelay,
        onOpenDmRelays: _openDmRelays,
        identity: _identity,
        wotStatus: _wotStatus,
        loadImages: widget.loadImages,
        actionRefreshPending: _actionRefreshTimer != null ||
            _pendingProfileRefresh ||
            _pendingFeedRefresh,
      ),
    );
  }
}
