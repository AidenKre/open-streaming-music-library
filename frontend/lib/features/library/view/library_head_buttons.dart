import 'package:flutter/widgets.dart';
import 'package:frontend/models/library_shuffle.dart';

/// Plays the whole library in a random order, on the first line of a compact
/// page. It reads 'Shuffle', or shows only its sign.
///
/// A screen reader hears the label of [shuffle], 'Shuffle library', and after
/// it why the button is off, where it is.
class LibraryShuffleButton extends StatelessWidget {
  const LibraryShuffleButton(
    this.shuffle, {
    super.key,
    required this.showsWord,
    required this.onTap,
  });

  final LibraryShuffle shuffle;

  /// Whether there is room for its word: the bell of the frame takes that on a
  /// phone.
  final bool showsWord;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}

/// Leads to the settings, on the first line of a compact page: a sign, spoken
/// as 'Settings'.
class SettingsSignButton extends StatelessWidget {
  const SettingsSignButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
