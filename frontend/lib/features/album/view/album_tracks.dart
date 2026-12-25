import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/track_row.dart';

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

  /// So many rows before the end of the list more tracks are asked for.
  static const _rowsAhead = 10;

  @override
  Widget build(BuildContext context) {
    final rows = state.rows;
    final columns = {
      if (rows.any((row) => row.artist != null)) TrackColumn.artist,
      TrackColumn.state,
    };
    final asking = state.moreStatus is LoadingStatus
        ? math.max(0, rows.length - _rowsAhead)
        : null;
    return SliverList.builder(
      itemCount: rows.length,
      itemBuilder: (_, index) => _ToldWhenBuilt(
        key: keyOf(rows[index].id),
        onBuilt: index == asking ? commands.loadMore : null,
        child: SizedBox(height: rowHeight, child: _row(rows[index], columns)),
      ),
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
    actions: [
      if (row.canPlay)
        for (final (:kind, :label) in hoverActions)
          RowAction(
            label: label,
            enabled: !state.isBusy,
            onTap: () => commands.pressRowAction(row.id, kind),
          ),
    ],
    onTap: commands.tapRow,
    onLongPress: commands.longPressRow,
    onRightClick: commands.rightClickRow,
    onMore: commands.pressRowMore,
    onDownload: row.offersDownload ? commands.pressRowDownload : null,
  );
}

/// Calls [onBuilt] after the frame in which [child] is first built with one.
class _ToldWhenBuilt extends StatefulWidget {
  const _ToldWhenBuilt({super.key, required this.onBuilt, required this.child});

  final VoidCallback? onBuilt;
  final Widget child;

  @override
  State<_ToldWhenBuilt> createState() => _ToldWhenBuiltState();
}

class _ToldWhenBuiltState extends State<_ToldWhenBuilt> {
  @override
  void initState() {
    super.initState();
    _tell();
  }

  @override
  void didUpdateWidget(_ToldWhenBuilt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onBuilt == null) _tell();
  }

  void _tell() {
    if (widget.onBuilt == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onBuilt?.call();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
