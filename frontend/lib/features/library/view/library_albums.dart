import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_grid.dart';
import 'package:frontend/features/library/view/library_row_parts.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/cover.dart';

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
  Widget build(BuildContext context) {
    final albums = state.rows.cast<LibraryAlbumRow>();
    return LibraryGrid(
      tile: .cover,
      itemCount: albums.length,
      keyOf: (index) => libraryRowKey(albums[index].id),
      itemBuilder: (index) => _card(albums[index]),
      onNearEnd: state.moreStatus is LoadingStatus ? commands.loadMore : null,
    );
  }

  Card _card(LibraryAlbumRow album) => Card(
    id: album.id,
    kind: .album,
    cover: Cover(album.coverArtId, seed: album.title.length),
    title: album.title,
    factLines: [?album.artist],
    isPlaying: album.isPlaying,
    download: album.download ?? const CollectionNotDownloaded(),
    canPlay: album.canPlay,
    actions: libraryRowActions(album, state: state, commands: commands),
    alwaysShowsMore: state.alwaysShowsRowMenu,
    onTap: commands.tapRow,
    onLongPress: commands.longPressRow,
    onRightClick: commands.rightClickRow,
    onMore: commands.pressRowMore,
  );
}
