import 'package:flutter/widgets.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/view/queue_current_track.dart';
import 'package:frontend/features/queue/view/queue_heads.dart';
import 'package:frontend/features/queue/view/queue_measures.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/track_row.dart';

/// One entry of the queue with the [heading] above it, if it has one: a row
/// with an x, or the block of the current track.
class QueueItem extends StatefulWidget {
  const QueueItem(
    this.row,
    this.commands, {
    super.key,
    required this.measures,
    required this.heading,
    required this.hasClear,
    required this.takesFocus,
    required this.onRemove,
  });

  final QueueRow row;
  final QueueCommands commands;
  final QueueMeasures measures;
  final QueueHeading? heading;

  /// Whether Clear stands beside the [heading].
  final bool hasClear;

  /// Whether the x gets the keyboard focus once this is true.
  final bool takesFocus;

  /// Called for the x, with whether the keyboard focus was on it.
  final ValueChanged<bool> onRemove;

  @override
  State<QueueItem> createState() => _QueueItemState();
}

class _QueueItemState extends State<QueueItem> {
  /// Around the row and its x. It takes no focus itself.
  final _inRow = FocusNode(canRequestFocus: false, skipTraversal: true);

  @override
  void initState() {
    super.initState();
    if (widget.takesFocus) _focusRemove();
  }

  @override
  void didUpdateWidget(QueueItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.takesFocus && !oldWidget.takesFocus) _focusRemove();
  }

  void _focusRemove() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _remove?.requestFocus();
  });

  /// The x stands inside the row, so it is the deepest part with a focus.
  FocusNode? get _remove =>
      _inRow.descendants.where((node) => node.canRequestFocus).firstOrNull;

  @override
  void dispose() {
    _inRow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final QueueItem(:row, :measures, :heading) = widget;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        if (heading != null)
          SizedBox(
            height: measures.heading,
            child: QueueGroupHeading(
              heading.text,
              ink: row.isAddedByHand ? .firstInk : .secondInk,
              measures: measures,
              onClear: widget.hasClear ? widget.commands.pressClear : null,
            ),
          ),
        Expanded(
          child: row.stage == .current
              ? QueueCurrentTrack(row, widget.commands, measures: measures)
              : Focus.withExternalFocusNode(
                  focusNode: _inRow,
                  includeSemantics: false,
                  child: _row(),
                ),
        ),
      ],
    );
  }

  Widget _row() {
    final QueueItem(:row, :measures, :commands) = widget;
    final id = row.entryId;
    return Padding(
      padding: EdgeInsets.only(
        left: measures.rowLeft,
        right: measures.rowRight,
      ),
      child: TrackRow(
        id: '$id',
        number: row.number,
        cover: Cover(row.coverArtId, seed: id),
        title: row.title,
        artist: row.artist,
        length: row.length,
        isNext: row.number == 1,
        canPlay: row.canPlay,
        onTap: (_) => commands.tapRow(id),
        onLongPress: (_, anchor) => commands.longPressRow(id, anchor),
        onRightClick: (_, anchor) => commands.rightClickRow(id, anchor),
        onRemove: (_) => widget.onRemove(_remove?.hasPrimaryFocus ?? false),
      ),
    );
  }
}
