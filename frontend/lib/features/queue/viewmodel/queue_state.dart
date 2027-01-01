import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/ui/queue_origin.dart';

/// Shown when the rows of the queue could not be read, or not read again.
const queueLoadFailedMessage = "Couldn't load the queue.";

/// Shown when more rows of the queue could not be read.
const queueRowsFailedMessage = "Couldn't load more of the queue.";

/// Where the queue is shown.
enum QueuePlacement {
  /// The Queue tab.
  tab(startsAfterCurrent: false),

  /// The panel beside a page.
  docked(startsAfterCurrent: false),

  /// The full player.
  player(startsAfterCurrent: true);

  const QueuePlacement({required this.startsAfterCurrent});

  /// Whether the list has only the tracks to come.
  final bool startsAfterCurrent;
}

/// The queue as one of its places draws it.
final class QueueState extends ValueEqual {
  QueueState({
    required this.status,
    required List<QueueRow> rows,
    required this.beforeStatus,
    required this.afterStatus,
    required this.place,
    required this.scrolledToCurrent,
    required List<QueueHeading> headings,
    required this.queuedCount,
    required this.queuedLength,
    required this.canClear,
    required this.queueId,
    required this.waitingFrom,
  }) : rows = List.unmodifiable(rows),
       headings = List.unmodifiable(headings);

  /// Empty when nothing plays or the list has no row. An [ErrorStatus] says
  /// [queueLoadFailedMessage]; beside [rows] it means that they may be out of
  /// date.
  final LoadStatus status;

  /// A stretch of the queue in play order.
  final List<QueueRow> rows;

  /// What stands before [rows]: a [LoadingStatus] while more may come, an
  /// [ErrorStatus] with [queueRowsFailedMessage] after a failed read, else a
  /// [ReadyStatus].
  final LoadStatus beforeStatus;

  /// As [beforeStatus], after [rows].
  final LoadStatus afterStatus;

  /// Where the list has to stand whenever a state comes; null to leave it.
  final QueuePlace? place;

  /// Whether the row of the current track is on screen.
  final bool scrolledToCurrent;

  /// One above each row where tracks to come begin that were added by hand, or
  /// that were not. It names and counts all of these, also those further down.
  /// Without those whose number or origin is not read yet.
  final List<QueueHeading> headings;

  /// How many tracks come after the current one in the whole queue. Null while
  /// nothing plays.
  final int? queuedCount;

  /// How long they take. Null when the length of one is unknown, and until it
  /// is read.
  final Duration? queuedLength;

  /// Whether a track added by hand is still to come.
  final bool canClear;

  /// Tells one stored queue from another. Null while nothing plays. Never
  /// shown.
  final int? queueId;

  /// Where the tracks of a stored queue come from that is not shown because
  /// streams cannot be played. Null when there is none.
  final QueueOrigin? waitingFrom;

  /// This state with the list standing at [place].
  QueueState standingAt(QueuePlace? place, {required bool scrolledToCurrent}) =>
      QueueState(
        status: status,
        rows: rows,
        beforeStatus: beforeStatus,
        afterStatus: afterStatus,
        place: place,
        scrolledToCurrent: scrolledToCurrent,
        headings: headings,
        queuedCount: queuedCount,
        queuedLength: queuedLength,
        canClear: canClear,
        queueId: queueId,
        waitingFrom: waitingFrom,
      );

  @override
  List<Object?> get fields => [
    status,
    rows,
    beforeStatus,
    afterStatus,
    place,
    scrolledToCurrent,
    headings,
    queuedCount,
    queuedLength,
    canClear,
    queueId,
    waitingFrom,
  ];
}

/// The row at [index] is the first on screen, scrolled [offset] past its top.
final class QueuePlace extends ValueEqual {
  const QueuePlace(this.index, this.offset);

  final int index;
  final double offset;

  @override
  List<Object?> get fields => [index, offset];
}

/// [text] stands above the row at [index].
final class QueueHeading extends ValueEqual {
  const QueueHeading(this.text, {required this.index});

  final String text;
  final int index;

  @override
  List<Object?> get fields => [text, index];
}

enum QueueRowStage { played, current, toCome }

/// One entry of the queue. What is not known of its track is null.
final class QueueRow extends ValueEqual {
  const QueueRow({
    required this.entryId,
    required this.stage,
    required this.number,
    required this.title,
    required this.artist,
    required this.coverArtId,
    required this.length,
    required this.isAddedByHand,
    required this.canPlay,
  });

  /// What the commands take. A track that is queued twice has two. Never shown.
  final int entryId;
  final QueueRowStage stage;

  /// Its place among the tracks to come, from 1; null unless it is one.
  final int? number;

  final String title;
  final String? artist;
  final int? coverArtId;
  final Duration? length;
  final bool isAddedByHand;

  /// False while streams cannot be played and it does not play from this
  /// device.
  final bool canPlay;

  @override
  List<Object?> get fields => [
    entryId,
    stage,
    number,
    title,
    artist,
    coverArtId,
    length,
    isAddedByHand,
    canPlay,
  ];
}
