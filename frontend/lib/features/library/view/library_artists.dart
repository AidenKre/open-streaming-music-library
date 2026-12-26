import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_grid.dart';
import 'package:frontend/features/library/view/library_row_parts.dart';
import 'package:frontend/features/library/view/library_words.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/artist_card.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';
import 'package:frontend/ui/design/told_when_built.dart';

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

  /// So many rows before the last one more artists are asked for.
  static const _rowsAhead = 10;

  VoidCallback? get _onNearEnd =>
      state.moreStatus is LoadingStatus ? commands.loadMore : null;

  @override
  Widget build(BuildContext context) {
    final artists = state.rows.cast<LibraryArtistRow>();
    if (!isWide) return _rows(artists);
    return LibraryGrid(
      tile: .artistCard,
      itemCount: artists.length,
      keyOf: (index) => libraryRowKey(artists[index].id),
      itemBuilder: (index) => _card(artists[index]),
      onNearEnd: _onNearEnd,
    );
  }

  Widget _rows(List<LibraryArtistRow> artists) {
    final asking = artists.isEmpty
        ? null
        : artists[math.max(0, artists.length - _rowsAhead)].id;
    return rowsWithKeptFocus(
      artists,
      keyOf: (artist) => libraryRowKey(artist.id),
      rowOf: (artist) => ToldWhenBuilt(
        onBuilt: artist.id == asking ? _onNearEnd : null,
        child: _row(artist),
      ),
    );
  }

  static Cover _pictureOf(LibraryArtistRow artist) =>
      Cover(artist.coverArtId, shape: .round, seed: artist.name.length);

  ArtistRow _row(LibraryArtistRow artist) => ArtistRow(
    id: artist.id,
    cover: _pictureOf(artist),
    name: artist.name,
    factLines: artist.facts?.rowLines ?? const [],
    isPlaying: artist.isPlaying,
    download: artist.download ?? const CollectionNotDownloaded(),
    canPlay: artist.canPlay,
    ruled: true,
    actions: libraryRowActions(artist, state: state, commands: commands),
    alwaysShowsMore: state.alwaysShowsRowMenu,
    onTap: commands.tapRow,
    onPlay: commands.pressPlayArtist,
    onShuffle: commands.pressShuffleArtist,
    onLongPress: commands.longPressRow,
    onRightClick: commands.rightClickRow,
    onMore: commands.pressRowMore,
  );

  ArtistCard _card(LibraryArtistRow artist) => ArtistCard(
    id: artist.id,
    cover: _pictureOf(artist),
    name: artist.name,
    factLines: artist.facts?.cardLines ?? const [],
    albumCovers: [
      for (final cover in artist.facts?.coverArtIds ?? const <int>[])
        Cover(cover),
    ],
    albumCount: artist.facts?.albumCount,
    isPlaying: artist.isPlaying,
    download: artist.download ?? const CollectionNotDownloaded(),
    canPlay: artist.canPlay,
    actions: libraryRowActions(artist, state: state, commands: commands),
    alwaysShowsMore: state.alwaysShowsRowMenu,
    onTap: commands.tapRow,
    onPlay: commands.pressPlayArtist,
    onShuffle: commands.pressShuffleArtist,
    onLongPress: commands.longPressRow,
    onRightClick: commands.rightClickRow,
    onMore: commands.pressRowMore,
  );
}
