import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// White QR tile shared by every payment/key surface. QR codes always render
/// on solid white for scanner reliability, independent of the active theme;
/// the tile padding and radius follow the component standard (8/8).
class MolStrQrBox extends StatelessWidget {
  const MolStrQrBox({
    super.key,
    required this.data,
    required this.size,
    this.version = QrVersions.auto,
  });

  final String data;
  final double size;
  final int version;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
      ),
      child: QrImageView(
        data: data,
        version: version,
        size: size,
        backgroundColor: Colors.white,
      ),
    );
  }
}
