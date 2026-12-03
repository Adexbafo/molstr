import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/navigation/molstr_tab.dart';
import '../../core/nostr/relay_health.dart';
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
/// Owns no state: [body] is the (already stateful) IndexedStack of tab pages,
/// and every callback comes from the caller, so existing state management and
/// routing are untouched.
class AdaptiveShell extends StatelessWidget {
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
  }) : assert(
          labels.length == icons.length &&
              labels.length == unreadCounts.length,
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

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        // N = new note, Esc = close the topmost dialog/sheet. The actions
        // guard against firing while a text field has focus.
        const SingleActivator(LogicalKeyboardKey.keyN): const _NewNoteIntent(),
        const SingleActivator(LogicalKeyboardKey.escape):
            const _EscapeIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _NewNoteIntent: CallbackAction<_NewNoteIntent>(
            onInvoke: (_) {
              if (!_focusIsInEditableText(context)) onCompose();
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
        child: body,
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
          selectedIndex: bottomNavSelectedIndex,
          onDestinationSelected: (i) =>
              onDestinationSelected(MolStrTab.primary[i].index),
          labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
          destinations: [
            for (final tab in MolStrTab.primary)
              NavigationDestination(
                icon: NavBadge(
                  count: unreadCounts[tab.index],
                  child: Icon(icons[tab.index]),
                ),
                label: labels[tab.index],
              ),
          ],
        ),
      ),
      floatingActionButton: currentIndex == 0 ? floatingActionButton : null,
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
                  child: body,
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
                  child: body,
                ),
              ),
            ),
            const VerticalDivider(width: 1),
            _StatusPane(
              torEnabled: torEnabled,
              relays: relays,
              onOpenRelaySettings: onOpenRelaySettings,
            ),
          ],
        ),
      ),
    );
  }

  Widget _rail(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: IntrinsicHeight(
              child: NavigationRail(
                minWidth: 76,
                selectedIndex: currentIndex,
                labelType: NavigationRailLabelType.all,
                onDestinationSelected: onDestinationSelected,
                leading: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: FloatingActionButton.small(
                    heroTag: 'rail-compose',
                    tooltip: 'Create note (N)',
                    onPressed: onCompose,
                    child: const Icon(Icons.add),
                  ),
                ),
                destinations: [
                  for (var i = 0; i < labels.length; i++)
                    NavigationRailDestination(
                      icon: NavBadge(
                        count: unreadCounts[i],
                        child: Icon(icons[i]),
                      ),
                      label: Text(labels[i]),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  PreferredSizeWidget _appBar(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final width = MediaQuery.sizeOf(context).width;
    final isCompactWidth = width < 520;
    final isTightActions = width < 460;

    return AppBar(
      centerTitle: false,
      titleSpacing: isTightActions ? 8 : (isCompactWidth ? 12 : 16),
      title: Row(
        children: [
          SvgPicture.asset(
            'assets/logo/molstr_icon.svg',
            width: isTightActions ? 24 : (isCompactWidth ? 28 : 30),
            height: isTightActions ? 24 : (isCompactWidth ? 28 : 30),
            semanticsLabel: 'MolStr logo',
          ),
          SizedBox(width: isTightActions ? 6 : (isCompactWidth ? 8 : 10)),
          if (isCompactWidth)
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'MolStr',
                    style: textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                    ),
                    maxLines: 1,
                    softWrap: false,
                  ),
                  Text(
                    labels[currentIndex],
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
              'MolStr',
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
                labels[currentIndex],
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
        IconButton(
          tooltip: 'Settings',
          padding: isTightActions ? const EdgeInsets.all(6) : null,
          constraints: isTightActions
              ? const BoxConstraints(minWidth: 36, minHeight: 36)
              : null,
          visualDensity: isTightActions
              ? VisualDensity.compact
              : VisualDensity.standard,
          onPressed: () => onDestinationSelected(MolStrTab.settings.index),
          icon: const Icon(Icons.settings_outlined),
        ),
        SizedBox(
          width: isTightActions ? 36 : null,
          child: PopupMenuButton<String>(
            tooltip: 'More',
            padding: isTightActions ? EdgeInsets.zero : const EdgeInsets.all(8),
            icon: const Icon(Icons.more_vert),
            onSelected: (value) {
              if (value == 'games') {
                onDestinationSelected(MolStrTab.games.index);
              }
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'games',
                child: ListTile(
                  leading: Icon(Icons.sports_esports_outlined),
                  title: Text('Games'),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.only(right: isTightActions ? 6 : 12),
          child: PrivacyStatusPill(
            torEnabled: torEnabled,
            relays: relays,
            onOpenRelaySettings: onOpenRelaySettings,
            onOpenTorSettings: onOpenRelaySettings,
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
    required this.relays,
    required this.onOpenRelaySettings,
  });

  final bool torEnabled;
  final List<String> relays;
  final VoidCallback onOpenRelaySettings;

  @override
  State<_StatusPane> createState() => _StatusPaneState();
}

class _StatusPaneState extends State<_StatusPane> {
  final _healthService = RelayHealthService();
  List<RelayHealth>? _health;
  bool _measuring = false;

  @override
  void didUpdateWidget(covariant _StatusPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.relays != widget.relays) {
      _health = null;
    }
  }

  Future<void> _measure() async {
    if (_measuring || widget.relays.isEmpty) return;
    setState(() => _measuring = true);
    final results = await _healthService.measureAll(widget.relays);
    if (!mounted) return;
    setState(() {
      _health = results;
      _measuring = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    final health = _health;

    return SizedBox(
      width: statusPaneWidth,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Row(
                children: [
                  Expanded(child: Text('Status', style: textTheme.titleMedium)),
                  IconButton(
                    tooltip: 'Ping relays',
                    onPressed: _measuring ? null : _measure,
                    icon: _measuring
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child:
                                CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.speed, size: 18),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: Icon(
                  widget.torEnabled ? Icons.shield : Icons.shield_outlined,
                  color: widget.torEnabled
                      ? tokens.statusSecure
                      : tokens.textMuted,
                ),
                title: Text(widget.torEnabled ? 'Tor active' : 'Tor off'),
                subtitle: Text(
                  widget.torEnabled
                      ? 'Traffic goes through your SOCKS5 proxy.'
                      : 'Relays can see your IP address.',
                  style: textTheme.bodySmall
                      ?.copyWith(color: tokens.textMuted),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: Text(
                  '${widget.relays.length} relay'
                  '${widget.relays.length == 1 ? '' : 's'} configured',
                  style: tabularStyle(textTheme.titleSmall),
                ),
                subtitle: Text(
                  health == null
                      ? 'Tap the speed icon to measure reachability.'
                      : '${health.where((r) => r.ok).length} of '
                          '${health.length} reachable',
                  style: tabularStyle(
                    textTheme.bodySmall?.copyWith(color: tokens.textMuted),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (widget.relays.isNotEmpty)
              Expanded(
                child: Card(
                  child: ListView(
                    padding: const EdgeInsets.all(8),
                    children: [
                      for (final relay in widget.relays)
                        _buildRelayRow(context, relay, health),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: widget.onOpenRelaySettings,
                icon: const Icon(Icons.tune, size: 16),
                label: const Text('Relay settings'),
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
    final match = health
        ?.where((r) => r.relay == relay)
        .toList(growable: false);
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
                style: textTheme.bodySmall
                    ?.copyWith(color: tokens.statusWarning),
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
      trailing: trailing,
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
