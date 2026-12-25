import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';

/// The albums of the shown list as a sliver: a grid of covers, each with its
/// title and its artist where that is known. A cover has no play button.
///
/// Only those in and near the window are built, and near the end more are asked
/// for while more may follow.
class LibraryAlbums extends StatelessWidget {
  const LibraryAlbums(this.state, this.commands, {super.key});

  /// Its rows are albums.
  final LibraryState state;
  final LibraryCommands commands;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
