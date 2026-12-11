// The app uses Flutter Material across supported toolchains.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Informational only: receipt verification remains disabled. When it is
/// enabled later, the notice must be shown before automatic provider lookups.
class ZapVerificationPrivacyNotice extends StatelessWidget {
  const ZapVerificationPrivacyNotice({super.key});

  @override
  Widget build(BuildContext context) => const Card(
        child: ListTile(
          leading: Icon(Icons.verified_user_outlined),
          title: Text('Zap receipt verification: not active yet'),
          subtitle: Text(
            'User-initiated external-wallet zaps contact the recipient’s '
            'Lightning provider when you request an invoice. When automatic '
            'receipt checks become available, MolStr will automatically check '
            'note authors’ Lightning providers. Providers can see which '
            'Lightning address was requested and when. Without Tor, they can '
            'see your IP address. Supported Tor lookups use a Tor exit '
            'address and fail closed if the proxy cannot be used. Receipt '
            'totals and connected-wallet payments remain unavailable for now.',
          ),
        ),
      );
}
