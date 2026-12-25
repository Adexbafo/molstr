// The app uses Flutter Material across supported toolchains.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Receipt checks are explicit per note. This notice is also repeated before
/// the user can trigger a provider lookup in the verification sheet.
class ZapVerificationPrivacyNotice extends StatelessWidget {
  const ZapVerificationPrivacyNotice({super.key});

  @override
  Widget build(BuildContext context) => const Card(
        child: ListTile(
          leading: Icon(Icons.verified_user_outlined),
          title: Text('Zap receipt verification: on demand'),
          subtitle: Text(
            'User-initiated external-wallet zaps contact the recipient’s '
            'Lightning provider when you request an invoice. Use Verify zaps '
            'on a note and then Check receipts now for an optional observed '
            'subtotal. Merely scrolling does not automatically check providers. '
            'Providers see which Lightning address was requested and when. '
            'Without Tor they see your IP address; supported Tor lookups fail '
            'closed without direct fallback. Badges authenticate provider '
            'assertions, not independent settlement or the human payee. '
            'Evidence expires; snapshots are never added together. '
            'Connected-wallet zaps require a separate explicit review and payment confirmation. Automatic zap notifications remain disabled.',
          ),
        ),
      );
}
