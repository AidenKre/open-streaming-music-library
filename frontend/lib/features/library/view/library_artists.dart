import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';

/// The artists of the shown list as a sliver: framed cards in a grid on a wide
/// page, otherwise rows with a rule below each.
///
/// Each has Play and Shuffle for that artist, off while nothing of the artist
/// can play, and '...'. Facts that are not read yet are left out. Only those
/// in and near the window are built, and near the end more are asked for while
/// more may follow.
class LibraryArtists extends StatelessWidget {
  const LibraryArtists(
    this.state,
    this.commands, {
    super.key,
    required this.isWide,
  });

  /// Its rows are artists.
  final LibraryState state;
  final LibraryCommands commands;
  final bool isWide;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
