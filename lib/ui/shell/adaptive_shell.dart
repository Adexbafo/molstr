import 'dart:async';

import '../widgets/build_identity_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/navigation/molstr_tab.dart';
import '../../core/nostr/relay_health.dart';
import '../../core/nostr/relay_health_session.dart';
import '../../core/network/tor_proxy_service.dart';
import '../../core/nostr/identity_service.dart';
import '../theme/app_design_tokens.dart';
import '../widgets/nav_badge.dart';
import '../widgets/privacy_status_pill.dart';

/// Canonical layout breakpoints.
///
///  < 600  — compact (phones): bottom NavigationBar + FAB compose
///  600–840 — medium (tablets/foldables): NavigationRail + 680dp column
///  >= 840 — expanded (desktop): rail + 680dp column + status pane
const compactBreakpoint = 600.0;
const expandedBreakpoint = 840.0;
const feedMaxWidth = 680.0;
const statusPaneWidth = 320.0;

/// Cross-platform adaptive navigation shell.
///
/// The caller owns the tab pages and navigation. This shell owns only status
/// pane visibility and explicitly requested, context-scoped relay observations.
class AdaptiveShell extends StatefulWidget {
  const AdaptiveShell({
    super.key,
    required this.labels,
    required this.icons,
    required this.unreadCounts,
    required this.currentIndex,
    required this.onDestinationSelected,
    required this.body,
    required this.torEnabled,
    required this.relays,
    required this.onOpenRelaySettings,
    required this.onCompose,
    required this.bottomNavSelectedIndex,
    this.floatingActionButton,
    this.messagesFloatingActionButton,
    this.onNewMessage,
    this.preferences,
    this.onRemoveRelay,
    this.onOpenDmRelays,
    this.identity,
    this.wotStatus = 'none',
    this.loadImages = false,
    this.actionRefreshPending = false,
    this.routing,
    @visibleForTesting this.relayHealthOverride,
  }) : assert(
          labels.length == icons.length && labels.length == unreadCounts.length,
          'labels, icons and unreadCounts must have the same length',
        );

  final List<String> labels;
  final List<IconData> icons;
  final List<int> unreadCounts;
  final int currentIndex;
  final ValueChanged<int> onDestinationSelected;

  /// The IndexedStack (or any body) of tab pages, owned by the caller.
  final Widget body;

  final bool torEnabled;
  final List<String> relays;
  final VoidCallback onOpenRelaySettings;
  final VoidCallback onCompose;

  /// Which primary destination the phone bottom bar highlights (index into
  /// [MolStrTab.primary], always valid). When a secondary destination is
  /// active (Games via the ⋮ menu, Settings via the gear), the caller keeps
  /// highlighting the last primary tab it showed.
  final int bottomNavSelectedIndex;
  final Widget? floatingActionButton;
  final Widget? messagesFloatingActionButton;
  final VoidCallback? onNewMessage;
  final SharedPreferences? preferences;
  final Future<void> Function(String url)? onRemoveRelay;
  final VoidCallback? onOpenDmRelays;
  final Identity? identity;
  final String wotStatus;
  final bool loadImages;
  final bool actionRefreshPending;
  final TorProxyService? routing;
  @visibleForTesting
  final RelayHealthService? relayHealthOverride;

  @override
  State<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends State<AdaptiveShell> {
  static const _statusPanePreference = 'shell.statusPaneExpanded';
  bool _statusPaneExpanded = true;

  late final RelayHealthSession _relayHealth;
  // Relay-list updates can arrive during an owner build. Notify an open modal
  // after that frame rather than notifying listeners during build.
  final _relayContextChanges = ValueNotifier<int>(0);
  bool get _torEnabled => widget.routing?.config.enabled ?? widget.torEnabled;

  Future<void> _pingPrivacyRelays(BuildContext context, int revision) async {
    final results = await _relayHealth.measure(expectedRevision: revision);
    if (!mounted || !context.mounted) return;
    final observed = results == null ? null : _relayHealth.results;
    final message = observed == null
        ? _relayHealth.message
        : '${observed.where((result) => result.ok).length} of '
            '${observed.length} checked relays reachable (last check)';
    if (message == null) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _healthChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _statusPaneExpanded =
        widget.preferences?.getBool(_statusPanePreference) ?? true;
    _relayHealth = RelayHealthSession(
      currentRelays: () => widget.relays,
      currentRouting: () =>
          widget.routing ?? TorProxyService.activeInstalledService,
      service: widget.relayHealthOverride,
    )..addListener(_healthChanged);
  }

  @override
  void didUpdateWidget(covariant AdaptiveShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = _relayHealth.revision;
    _relayHealth.refreshContext();
    if (_relayHealth.revision != before) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _relayContextChanges.value = _relayHealth.revision;
      });
    }
  }

  @override
  void dispose() {
    _relayHealth.removeListener(_healthChanged);
    _relayHealth.dispose();
    _relayContextChanges.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        // N = new note, Esc = close the topmost dialog/sheet. The actions
        // guard against firing while a text field has focus.
        const SingleActivator(LogicalKeyboardKey.keyN): const _NewNoteIntent(),
        const SingleActivator(LogicalKeyboardKey.escape): const _EscapeIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _NewNoteIntent: CallbackAction<_NewNoteIntent>(
            onInvoke: (_) {
              if (!_focusIsInEditableText(context)) widget.onCompose();
              return null;
            },
          ),
          _EscapeIntent: CallbackAction<_EscapeIntent>(
            onInvoke: (_) {
              Navigator.of(context, rootNavigator: true).maybePop();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Builder(
            builder: (context) {
              final width = MediaQuery.sizeOf(context).width;
              if (width < compactBreakpoint) {
                return _compact(context);
              }
              if (width < expandedBreakpoint) {
                return _medium(context);
              }
              return _expanded(context);
            },
          ),
        ),
      ),
    );
  }

  Widget _compact(BuildContext context) {
    final tokens = context.tokens;
    return Scaffold(
      appBar: _appBar(context),
      body: SafeArea(
        top: false,
        bottom: false,
        child: widget.body,
      ),
      // Six icons-only destinations (beta redesign): labels hid because
      // eight always-shown labels wrapped badly on small phones; secondary
      // destinations live in the top bar.
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: tokens.borderSubtle)),
        ),
        child: NavigationBar(
          height: 64,
          selectedIndex: widget.bottomNavSelectedIndex,
          onDestinationSelected: (i) {
            HapticFeedback.selectionClick();
            widget.onDestinationSelected(MolStrTab.primary[i].index);
          },
          labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
          destinations: [
            for (final tab in MolStrTab.primary)
              NavigationDestination(
                icon: NavBadge(
                  count: widget.unreadCounts[tab.index],
                  child: Icon(widget.icons[tab.index]),
                ),
                label: widget.labels[tab.index],
              ),
          ],
        ),
      ),
      floatingActionButton: widget.currentIndex == MolStrTab.home.index
          ? widget.floatingActionButton
          : widget.currentIndex == MolStrTab.messages.index
              ? widget.messagesFloatingActionButton
              : null,
    );
  }

  Widget _medium(BuildContext context) {
    return Scaffold(
      appBar: _appBar(context),
      body: SafeArea(
        top: false,
        child: Row(
          children: [
            _rail(context),
            const VerticalDivider(width: 1),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: feedMaxWidth),
                  child: widget.body,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _expanded(BuildContext context) {
    return Scaffold(
      appBar: _appBar(context),
      body: SafeArea(
        top: false,
        child: Row(
          children: [
            _rail(context),
            const VerticalDivider(width: 1),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: feedMaxWidth),
                  child: widget.body,
                ),
              ),
            ),
            if (_statusPaneExpanded) ...[
              const VerticalDivider(width: 1),
              _StatusPane(
                healthSession: _relayHealth,
                torEnabled: _torEnabled,
                relays: widget.relays,
                onOpenRelaySettings: widget.onOpenRelaySettings,
                onOpenDmRelays: widget.onOpenDmRelays,
                onRemoveRelay: widget.onRemoveRelay,
                identity: widget.identity,
                wotStatus: widget.wotStatus,
                loadImages: widget.loadImages,
                actionRefreshPending: widget.actionRefreshPending,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _rail(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Size for the longest destination in the current font/text scale.
        // The fixed 76dp rail split "Notifications" over multiple lines.
        final theme = Theme.of(context);
        final railTheme = theme.navigationRailTheme;
        var railWidth = 100.0;
        for (final label in widget.labels) {
          for (final style in [
            railTheme.selectedLabelTextStyle ?? theme.textTheme.bodyMedium,
            railTheme.unselectedLabelTextStyle ?? theme.textTheme.bodyMedium,
          ]) {
            final painter = TextPainter(
              text: TextSpan(text: label, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 1,
            )..layout();
            final needed = painter.width + 32;
            if (needed > railWidth) railWidth = needed;
            painter.dispose();
          }
        }
        // Preserve room for the content at medium widths and extreme scaling.
        // Full labels remain available via tooltips if ellipsis is necessary.
        railWidth = railWidth.clamp(100.0, 192.0);
        return SizedBox(
          width: railWidth,
          height: constraints.maxHeight,
          child: NavigationRail(
            minWidth: railWidth,
            scrollable: true,
            selectedIndex: widget.currentIndex,
            labelType: NavigationRailLabelType.all,
            onDestinationSelected: (index) {
              HapticFeedback.selectionClick();
              widget.onDestinationSelected(index);
            },
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: FloatingActionButton.small(
                heroTag: 'rail-compose',
                tooltip: 'Create note (N)',
                onPressed: widget.onCompose,
                child: const Icon(Icons.add),
              ),
            ),
            destinations: [
              for (var i = 0; i < widget.labels.length; i++)
                NavigationRailDestination(
                  icon: NavBadge(
                    count: widget.unreadCounts[i],
                    child: Icon(widget.icons[i]),
                  ),
                  label: Tooltip(
                    message: widget.labels[i],
                    child: Text(
                      widget.labels[i],
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  PreferredSizeWidget _appBar(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final width = MediaQuery.sizeOf(context).width;
    final healthRevision = _relayHealth.revision;
    final identity = BuildIdentityScope.identityOf(context);
    final appName = identity?.displayName ?? 'MolStr';
    final isCompactWidth = width < 520;
    final isTightActions = width < 460;

    return AppBar(
      centerTitle: false,
      titleSpacing: isTightActions ? 8 : (isCompactWidth ? 12 : 16),
      title: Row(
        children: [
          if (width >= 360) ...[
            SvgPicture.asset(
              'assets/logo/molstr_icon.svg',
              width: isTightActions ? 24 : (isCompactWidth ? 28 : 30),
              height: isTightActions ? 24 : (isCompactWidth ? 28 : 30),
              semanticsLabel: '$appName logo',
            ),
            SizedBox(width: isTightActions ? 6 : (isCompactWidth ? 8 : 10)),
          ],
          if (isCompactWidth)
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          appName,
                          style: textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            height: 1.15,
                          ),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    widget.labels[widget.currentIndex],
                    style: textTheme.labelSmall?.copyWith(
                      color: tokens.textMuted,
                      height: 1.15,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            )
          else ...[
            Text(
              appName,
              style: textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
              maxLines: 1,
              softWrap: false,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                '·',
                style: textTheme.titleMedium?.copyWith(
                  color: tokens.textMuted,
                ),
              ),
            ),
            Flexible(
              child: Text(
                widget.labels[widget.currentIndex],
                style: textTheme.titleMedium?.copyWith(
                  color: tokens.textMuted,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ],
      ),
      actions: [
        if (width >= expandedBreakpoint)
          IconButton(
            tooltip: _statusPaneExpanded
                ? 'Collapse status pane'
                : 'Expand status pane',
            onPressed: () {
              setState(() => _statusPaneExpanded = !_statusPaneExpanded);
              widget.preferences
                  ?.setBool(_statusPanePreference, _statusPaneExpanded);
            },
            icon: Icon(
              _statusPaneExpanded
                  ? Icons.keyboard_double_arrow_right
                  : Icons.keyboard_double_arrow_left,
            ),
          ),
        IconButton(
          tooltip: 'Settings',
          padding: isTightActions ? const EdgeInsets.all(4) : null,
          constraints: isTightActions
              ? const BoxConstraints(minWidth: 32, minHeight: 32)
              : null,
          visualDensity:
              isTightActions ? VisualDensity.compact : VisualDensity.standard,
          onPressed: () {
            HapticFeedback.selectionClick();
            widget.onDestinationSelected(MolStrTab.settings.index);
          },
          style: widget.currentIndex == MolStrTab.settings.index
              ? IconButton.styleFrom(
                  backgroundColor: tokens.surfaceCard,
                  foregroundColor: Theme.of(context).colorScheme.primary,
                )
              : null,
          icon: Icon(
            widget.currentIndex == MolStrTab.settings.index
                ? Icons.settings
                : Icons.settings_outlined,
          ),
        ),
        // Day-3 beta #4: Games gets a visible icon in the top bar — the
        // hidden ⋮ menu made the feature too easy to miss.
        IconButton(
          tooltip: 'Games',
          padding: isTightActions ? const EdgeInsets.all(4) : null,
          constraints: isTightActions
              ? const BoxConstraints(minWidth: 32, minHeight: 32)
              : null,
          visualDensity:
              isTightActions ? VisualDensity.compact : VisualDensity.standard,
          onPressed: () {
            HapticFeedback.selectionClick();
            widget.onDestinationSelected(MolStrTab.games.index);
          },
          style: widget.currentIndex == MolStrTab.games.index
              ? IconButton.styleFrom(
                  backgroundColor: tokens.surfaceCard,
                  foregroundColor: Theme.of(context).colorScheme.primary,
                )
              : null,
          icon: Icon(
            widget.currentIndex == MolStrTab.games.index
                ? Icons.sports_esports
                : Icons.sports_esports_outlined,
          ),
        ),
        Padding(
          padding: EdgeInsets.only(right: isTightActions ? 4 : 12),
          child: PrivacyStatusPill(
            torEnabled: _torEnabled,
            relays: widget.relays,
            onOpenRelaySettings: widget.onOpenRelaySettings,
            onOpenTorSettings: widget.onOpenRelaySettings,
            onOpenDmRelays: widget.onOpenDmRelays,
            onPingRelays: () =>
                unawaited(_pingPrivacyRelays(context, healthRevision)),
            relayHealth: _relayHealth,
            relayContextChanges: _relayContextChanges,
            compact: isTightActions,
          ),
        ),
      ],
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Divider(height: 1, color: tokens.borderSubtle),
      ),
    );
  }
}

/// Contextual utility pane for expanded (>= 840dp) layouts: Tor routing
/// state, the relay set, and on-demand relay health measurements
/// (Milestone 3: relay health checks). Probing only happens when the user
/// taps refresh — never in the background.
class _StatusPane extends StatefulWidget {
  const _StatusPane({
    required this.torEnabled,
    required this.healthSession,
    required this.relays,
    required this.onOpenRelaySettings,
    this.onOpenDmRelays,
    this.onRemoveRelay,
    this.identity,
    this.wotStatus = 'none',
    this.loadImages = false,
    this.actionRefreshPending = false,
  });

  final bool torEnabled;
  final RelayHealthSession healthSession;
  final List<String> relays;
  final VoidCallback onOpenRelaySettings;
  final VoidCallback? onOpenDmRelays;
  final Future<void> Function(String url)? onRemoveRelay;
  final Identity? identity;
  final String wotStatus;
  final bool loadImages;
  final bool actionRefreshPending;

  @override
  State<_StatusPane> createState() => _StatusPaneState();
}

class _StatusPaneState extends State<_StatusPane> {
  int _segment = 0;
  List<RelayHealth>? get _health => widget.healthSession.results;
  bool get _measuring => widget.healthSession.busy;

  Future<void> _measure(int revision) async {
    await widget.healthSession.measure(expectedRevision: revision);
  }

  Future<void> _measureRelay(String relay, int revision) async {
    await widget.healthSession
        .measure(relay: relay, expectedRevision: revision);
  }

  String get _identityLabel {
    if (widget.identity == null) return 'Signed out';
    return switch (widget.identity!.type) {
      IdentityType.localKey => 'Local',
      IdentityType.amber => 'Amber',
      IdentityType.bunker => 'Bunker',
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;

    return SizedBox(
      width: statusPaneWidth,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Status', style: textTheme.titleMedium),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment<int>(value: 0, label: Text('Relays')),
                  ButtonSegment<int>(value: 1, label: Text('Session')),
                ],
                selected: {_segment},
                onSelectionChanged: (selection) =>
                    setState(() => _segment = selection.first),
                showSelectedIcon: false,
              ),
              const SizedBox(height: 8),
              _segment == 0
                  ? _buildRelaysTab(context, tokens, textTheme)
                  : _buildSessionTab(context, tokens, textTheme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRelaysTab(
    BuildContext context,
    AppDesignTokens tokens,
    TextTheme textTheme,
  ) {
    final health = _health;
    final revision = widget.healthSession.revision;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Card(
          child: ListTile(
            leading: Icon(
              widget.torEnabled ? Icons.shield : Icons.shield_outlined,
              color: widget.torEnabled ? tokens.statusSecure : tokens.textMuted,
            ),
            title: Text(widget.torEnabled ? 'Tor enabled' : 'Tor off'),
            subtitle: Text(
              widget.torEnabled
                  ? 'SOCKS5 routing is configured; connectivity is not verified.'
                  : 'Relays can see your IP address.',
              style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            dense: true,
            leading: const Icon(Icons.dns_outlined),
            title: Text(
              '${widget.relays.length} relay'
              '${widget.relays.length == 1 ? '' : 's'} configured',
              style: tabularStyle(textTheme.titleSmall),
            ),
            subtitle: Text(
              _health == null
                  ? 'Tap Ping relays to measure reachability.'
                  : '${_health!.where((r) => r.ok).length} of '
                      '${_health!.length} checked relays reachable (last check)',
              style: tabularStyle(
                textTheme.bodySmall?.copyWith(color: tokens.textMuted),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: _measuring ? null : () => _measure(revision),
              icon: _measuring
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.speed, size: 16),
              label: const Text('Ping relays'),
            ),
            if (widget.onOpenDmRelays != null)
              OutlinedButton.icon(
                onPressed: widget.onOpenDmRelays,
                icon: const Icon(Icons.forum_outlined, size: 16),
                label: const Text('DM relays'),
              ),
          ],
        ),
        if (widget.healthSession.message != null)
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(widget.healthSession.message!)),
        const SizedBox(height: 8),
        SizedBox(
          height: 180,
          child: Card(
            child: widget.relays.isEmpty
                ? const Center(child: Text('No relays configured'))
                : ListView(
                    padding: const EdgeInsets.all(8),
                    children: [
                      for (final relay in widget.relays)
                        _buildRelayRow(context, relay, health),
                    ],
                  ),
          ),
        ),
        const SizedBox(height: 8),
        TextButton.icon(
          onPressed: widget.onOpenRelaySettings,
          icon: const Icon(Icons.tune, size: 16),
          label: const Text('Relay settings'),
        ),
      ],
    );
  }

  Widget _buildSessionTab(
    BuildContext context,
    AppDesignTokens tokens,
    TextTheme textTheme,
  ) {
    return SizedBox(
      height: 220,
      child: Card(
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            ListTile(
              dense: true,
              leading: const Icon(Icons.badge_outlined),
              title: const Text('Identity'),
              trailing: _StatusBadge(_identityLabel),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.hub_outlined),
              title: const Text('Web of Trust'),
              trailing: _StatusBadge(widget.wotStatus),
            ),
            ListTile(
              dense: true,
              leading: Icon(
                widget.loadImages ? Icons.image : Icons.image_outlined,
              ),
              title: const Text('Load images'),
              trailing: _StatusBadge(widget.loadImages ? 'On' : 'Off'),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.schedule),
              title: const Text('Coalesced refresh'),
              trailing: _StatusBadge(
                widget.actionRefreshPending ? 'Pending' : 'Idle',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRelayRow(
    BuildContext context,
    String relay,
    List<RelayHealth>? health,
  ) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final revision = widget.healthSession.revision;
    final match =
        health?.where((r) => r.relay == relay).toList(growable: false);
    final result = (match == null || match.isEmpty) ? null : match.first;

    final dotColor = result == null
        ? tokens.textMuted
        : result.ok
            ? tokens.statusSecure
            : tokens.statusWarning;
    final trailing = result == null
        ? null
        : result.ok
            ? Text(
                '${result.latencyMs} ms',
                style: tokens.mono.copyWith(
                  fontSize: 11.5,
                  color: tokens.textMuted,
                ),
              )
            : Text(
                result.error ?? 'Failed',
                style:
                    textTheme.bodySmall?.copyWith(color: tokens.statusWarning),
              );

    return ListTile(
      dense: true,
      leading: Icon(
        Icons.circle,
        size: 8,
        color: dotColor,
      ),
      title: Text(
        relay,
        style: tokens.mono.copyWith(
          fontSize: 11.5,
          color: textTheme.bodyMedium?.color,
        ),
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: trailing,
      trailing: PopupMenuButton<String>(
        tooltip: 'Relay actions',
        onSelected: (action) async {
          if (action == 'ping') {
            await _measureRelay(relay, revision);
          } else if (action == 'copy') {
            await Clipboard.setData(ClipboardData(text: relay));
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Relay URL copied')),
              );
            }
          } else if (action == 'remove' && widget.onRemoveRelay != null) {
            await widget.onRemoveRelay!(relay);
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(
              value: 'ping',
              enabled: !_measuring,
              child: const Text('Ping relay')),
          const PopupMenuItem(value: 'copy', child: Text('Copy URL')),
          PopupMenuItem(
              value: 'remove',
              enabled: widget.onRemoveRelay != null,
              child: const Text('Remove relay')),
        ],
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: tokens.surfaceCard,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}

class _NewNoteIntent extends Intent {
  const _NewNoteIntent();
}

class _EscapeIntent extends Intent {
  const _EscapeIntent();
}

/// True when the current keyboard focus is inside a text field, so plain
/// letter shortcuts must not steal typing.
bool _focusIsInEditableText(BuildContext context) {
  final focusContext = FocusManager.instance.primaryFocus?.context;
  if (focusContext == null) return false;
  return focusContext.findAncestorStateOfType<EditableTextState>() != null;
}
