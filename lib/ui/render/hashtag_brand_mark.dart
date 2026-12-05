import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Brand marks for well-known hashtags.
///
/// Shared by rendered notes ([NoteText]) and the composer hashtag chips so
/// the two presentations stay identical (day-5 finding #4). Marks render
/// after the hashtag text in notes; in the composer they sit inside the chip.
Widget? hashtagBrandMark(String tag, {double size = 15}) {
  return switch (tag.toLowerCase()) {
    'molstr' => SvgPicture.asset(
        'assets/logo/molstr_icon.svg',
        width: size,
        height: size,
      ),
    'nostr' => SvgPicture.asset(
        'assets/tag_icons/nostr.svg',
        width: size,
        height: size,
      ),
    'bitcoin' => Icon(
        Icons.currency_bitcoin,
        size: size + 1,
        color: const Color(0xFFF7931A),
      ),
    'amethyst' => SvgPicture.asset(
        'assets/tag_icons/amethyst.svg',
        width: size,
        height: size,
      ),
    _ => null,
  };
}
