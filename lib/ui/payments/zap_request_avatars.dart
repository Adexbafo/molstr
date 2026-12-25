import 'package:flutter/material.dart';

import '../widgets/molstr_avatar.dart';

/// Presentation only, never receipt/payment authority. The caller must obtain
/// keys from the current authenticated aggregate, not raw kind-9735 events.
/// No metadata or remote images are fetched. A public request key can be
/// ephemeral/anonymous and does not establish the identity of a human donor.
class ZapRequestAvatars extends StatelessWidget {
  const ZapRequestAvatars({super.key, required this.senders});
  final List<String> senders;

  @override
  Widget build(BuildContext context) {
    final unique = senders.toSet().toList()..sort();
    final visible = unique.take(4).toList();
    if (visible.isEmpty) return const SizedBox.shrink();
    return Tooltip(
      message: '${unique.length} public zap request key(s); may be anonymous. '
          'Profile pictures are not fetched.',
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: 26 + (visible.length - 1) * 17,
          height: 28,
          child: Stack(children: [
            for (var i = 0; i < visible.length; i++)
              PositionedDirectional(
                  start: i * 17,
                  top: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: Theme.of(context).colorScheme.surface,
                            width: 1)),
                    child: Padding(
                        padding: const EdgeInsets.all(1),
                        child: MolStrAvatar(
                            key: ValueKey('observed-zapper-${visible[i]}'),
                            name: visible[i],
                            picture: null,
                            loadImages: false,
                            radius: 11)),
                  )),
          ]),
        ),
        if (unique.length > visible.length)
          Text('+${unique.length - visible.length}'),
      ]),
    );
  }
}
