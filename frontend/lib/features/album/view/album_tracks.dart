import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/rows_with_kept_focus.dart';

/// The rows of an album's tracks as a sliver, each as wide as its room.
///
/// While more tracks may follow, they are asked for as soon as one of the last
/// rows is built.
class AlbumTracks extends StatelessWidget {
  const AlbumTracks(
    this.state, {
    super.key,
    required this.keyOf,
    required this.rowHeight,
    required this.commands,
  });

  final AlbumState state;

  /// The key of the row of a track.
  final Key Function(String id) keyOf;

  /// Null for rows as high as they like to be.
  final double? rowHeight;

  final AlbumCommands commands;

  @override
  Widget build(BuildContext context) {
    final rows = state.rows;
    final columns = {
      if (rows.any((row) => row.artist != null)) TrackColumn.artist,
      TrackColumn.state,
    };
    return rowsWithKeptFocus(
      rows,
      keyOf: (row) => keyOf(row.id),
      rowOf: (row) => SizedBox(height: rowHeight, child: _row(row, columns)),
      onNearEnd: state.moreStatus is LoadingStatus ? commands.loadMore : null,
    );
  }

  TrackRow _row(AlbumTrackRow row, Set<TrackColumn> columns) => TrackRow(
    id: row.id,
    number: row.number,
    title: row.title,
    artist: row.artist,
    columns: columns,
    length: row.length,
    isPlaying: row.isPlaying,
    download: row.download,
    isConverting: row.isConverting,
    unsupportedCodec: row.unsupportedCodec,
    canPlay: row.canPlay,
    tickBox: switch (state.isSelecting) {
      false => null,
      true => row.isSelected ? .ticked : .empty,
    },
    ruled: true,
    actions: hoverRowActions(
      row.id,
      canPlay: row.canPlay,
      isBusy: state.isBusy,
      onPress: commands.pressRowAction,
    ),
    onTap: commands.tapRow,
    onLongPress: commands.longPressRow,
    onRightClick: commands.rightClickRow,
    onMore: commands.pressRowMore,
    onDownload: row.offersDownload ? commands.pressRowDownload : null,
  );
}
