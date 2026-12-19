import 'package:flutter/material.dart';

import '../../core/nostr/account_relay_import.dart';

/// Diagnostic result shown even when there are no additions. The timestamp is
/// the event author's claim, not proof this is the globally latest relay list.
Future<bool> showAccountRelayImportDialog(BuildContext context,
        AccountRelayImportReport report, List<String> additions) async =>
    await showDialog<bool>(
        context: context,
        builder: (context) {
          final event = report.event;
          final discovered =
              report.list?.relaysForReading() ?? const <String>[];
          return AlertDialog(
            title: const Text('Import account relays'),
            content: SizedBox(
                width: 480,
                child: SingleChildScrollView(
                    child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        '${report.responded.length}/${report.queried.length} lookup relays responded.'),
                    if (report.omitted > 0)
                      Text(
                          '${report.omitted} lookup relays omitted by the safety limit.'),
                    if (event == null)
                      const Text(
                          'No published account relay list was observed. Nothing will be changed.')
                    else ...[
                      Text(
                          'Observed list timestamp (UTC): ${DateTime.fromMillisecondsSinceEpoch(event.createdAt * 1000, isUtc: true).toIso8601String()}'),
                      const Text(
                          'Newest list observed in this lookup; other relays may have a newer version.'),
                      SelectableText('Observed event ID: ${event.id}'),
                      Text(
                          '${discovered.length} usable URLs · ${discovered.length - additions.length} already configured · ${additions.length} new'),
                      if (discovered.isEmpty)
                        const Text(
                            'This observed list has no usable URLs under the current relay policy.'),
                      const SizedBox(height: 12),
                      for (final url in discovered)
                        Text(
                            '${additions.contains(url) ? 'Add' : 'Already configured'}: $url'),
                      const SizedBox(height: 12),
                      const Text(
                          'Existing relays will be kept. Adding changes local connections only; it does not publish your relay list.'),
                    ],
                    if (report.responded.length < report.queried.length)
                      const Text(
                          'Lookup coverage is incomplete. Retry when connectivity improves or compare with your other device.'),
                  ],
                ))),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(additions.isEmpty ? 'Close' : 'Cancel')),
              if (additions.isNotEmpty)
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Add relays')),
            ],
          );
        }) ??
    false;
