import 'package:flutter/material.dart';

import '../../core/nostr/feed_curation.dart';
import '../theme/app_design_tokens.dart';

/// Displays a user's Web of Trust score and relationship tier relative to the
/// signed-in viewer.
///
/// In compact mode ([detailed] == false), renders only for accounts inside the
/// viewer's Web of Trust (or muted accounts) so dense feed cards stay clean.
/// In detailed mode ([detailed] == true, used on profile pages), always renders
/// the full score and tier, including `WoT 0 · Outside your Web of Trust`.
class WotBadge extends StatelessWidget {
  const WotBadge({
    super.key,
    required this.score,
    this.detailed = false,
  });

  final WebOfTrustScore score;
  final bool detailed;

  @override
  Widget build(BuildContext context) {
    final label = detailed ? score.profileLabel : score.compactLabel;
    if (label == null || label.isEmpty) {
      return const SizedBox.shrink();
    }

    final tokens = context.tokens;
    final scheme = Theme.of(context).colorScheme;
    final (Color fg, Color bg, IconData icon) = switch (score.tier) {
      WebOfTrustTier.self || WebOfTrustTier.directFollow => (
          tokens.statusSecure,
          tokens.statusSecure.withValues(alpha: 0.14),
          Icons.verified_user_outlined,
        ),
      WebOfTrustTier.secondHop => (
          scheme.primary,
          scheme.primary.withValues(alpha: 0.14),
          Icons.hub_outlined,
        ),
      WebOfTrustTier.muted => (
          scheme.error,
          scheme.error.withValues(alpha: 0.14),
          Icons.volume_off_outlined,
        ),
      WebOfTrustTier.outside => (
          tokens.textMuted,
          tokens.borderSubtle,
          Icons.shield_outlined,
        ),
    };

    return Tooltip(
      message: score.profileLabel,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: detailed ? 8 : 6,
          vertical: detailed ? 3 : 2,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: fg.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: detailed ? 13 : 11.5, color: fg),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tabularStyle(
                  Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: fg,
                        fontSize: detailed ? 11.5 : 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
