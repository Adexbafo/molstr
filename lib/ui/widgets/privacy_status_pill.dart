import 'package:flutter/material.dart';

import '../theme/app_design_tokens.dart';

/// Compact interactive status pill for the app bar: routing state + relay
/// count (e.g. "Tor On · 5 relays"). Tapping opens the privacy inspector.
class PrivacyStatusPill extends StatelessWidget {
  const PrivacyStatusPill({
    super.key,
    required this.torEnabled,
    required this.relays,
    required this.onOpenRelaySettings,
    this.onOpenTorSettings,
    this.compact = false,
  });

  final bool torEnabled;
  final List<String> relays;
  final VoidCallback onOpenRelaySettings;
  final VoidCallback? onOpenTorSettings;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final dot = torEnabled ? tokens.statusSecure : tokens.textMuted;

    return Semantics(
      button: true,
      label: 'Privacy status: ${torEnabled ? 'Tor active' : 'Tor off'}, '
          '${relays.length} relays configured. Opens details.',
      child: Tooltip(
        message: 'Tor ${torEnabled ? 'active' : 'off'} · ${relays.length} '
            'relays — tap for details',
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => showPrivacyInspector(
            context: context,
            torEnabled: torEnabled,
            relays: relays,
            onOpenRelaySettings: onOpenRelaySettings,
            onOpenTorSettings: onOpenTorSettings,
          ),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 10,
              vertical: compact ? 5 : 6,
            ),
            decoration: ShapeDecoration(
              shape: StadiumBorder(
                side: BorderSide(color: tokens.borderSubtle),
              ),
              color: tokens.surfaceCard,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.shield_outlined,
                  size: compact ? 14 : 15,
                  color: dot,
                ),
                const SizedBox(width: 5),
                Text(
                  '${torEnabled ? 'Tor On' : 'Tor Off'} · ${relays.length}',
                  style: tabularStyle(Theme.of(context).textTheme.labelSmall),
                  maxLines: 1,
                  softWrap: false,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens relay + proxy inspection as a modal sheet on compact windows and a
/// dialog on medium/expanded ones.
Future<void> showPrivacyInspector({
  required BuildContext context,
  required bool torEnabled,
  required List<String> relays,
  required VoidCallback onOpenRelaySettings,
  VoidCallback? onOpenTorSettings,
}) async {
  final compact = MediaQuery.sizeOf(context).width < 600;
  if (compact) {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (_) => _InspectorBody(
        torEnabled: torEnabled,
        relays: relays,
        onOpenRelaySettings: onOpenRelaySettings,
        onOpenTorSettings: onOpenTorSettings,
      ),
    );
  } else {
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Privacy status'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: _InspectorBody(
            torEnabled: torEnabled,
            relays: relays,
            onOpenRelaySettings: onOpenRelaySettings,
            onOpenTorSettings: onOpenTorSettings,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

class _InspectorBody extends StatelessWidget {
  const _InspectorBody({
    required this.torEnabled,
    required this.relays,
    required this.onOpenRelaySettings,
    this.onOpenTorSettings,
  });

  final bool torEnabled;
  final List<String> relays;
  final VoidCallback onOpenRelaySettings;
  final VoidCallback? onOpenTorSettings;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 520),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    torEnabled ? Icons.shield : Icons.shield_outlined,
                    size: 18,
                    color: torEnabled ? tokens.statusSecure : tokens.textMuted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      torEnabled ? 'Routing through Tor' : 'Direct connection',
                      style: textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                torEnabled
                    ? 'HTTP and WebSocket traffic go through your SOCKS5 proxy. '
                        'If the proxy is unavailable, connections fail instead of '
                        'falling back to a direct route.'
                    : 'Tor is off. Relays can see your IP address. Enable it in '
                        'Settings → Privacy.',
                style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
              ),
              const SizedBox(height: 16),
              Text(
                'Relays (${relays.length})',
                style: textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              if (relays.isEmpty)
                Text(
                  'No relays configured yet.',
                  style: textTheme.bodySmall?.copyWith(color: tokens.textMuted),
                )
              else
                // Plain Column, NOT a ListView: AlertDialog sizes its content by
                // intrinsic dimensions and RenderShrinkWrappingViewport throws on
                // intrinsic queries — the dialog used to fail layout behind the
                // modal barrier ("app dims and stops responding"). The outer
                // SingleChildScrollView already handles overflow.
                for (final relay in relays)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Icon(
                          Icons.dns_outlined,
                          size: 14,
                          color: tokens.textMuted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            relay,
                            style: tokens.mono.copyWith(
                              fontSize: 12,
                              color: textTheme.bodyMedium?.color,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      onOpenRelaySettings();
                    },
                    icon: const Icon(Icons.tune, size: 16),
                    label: const Text('Relay settings'),
                  ),
                  if (onOpenTorSettings != null)
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(context).pop();
                        onOpenTorSettings!();
                      },
                      icon: const Icon(Icons.shield_outlined, size: 16),
                      label: const Text('Tor settings'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
