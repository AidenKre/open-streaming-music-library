import 'package:frontend/features/queue/viewmodel/queue_reading.dart';
import 'package:frontend/features/queue/viewmodel/queue_rows_window.dart';
import 'package:frontend/features/queue/viewmodel/queue_state.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// The state of one place from the rows it shows ([window]) and what the app
/// knows of the queue ([reading]).
QueueState buildQueueState(QueueRowsWindow window, QueueReading reading) {
  final rows = _rows(window, reading);
  return QueueState(
    status: window.status,
    rows: rows,
    beforeStatus: window.beforeStatus,
    afterStatus: window.afterStatus,
    place: window.place,
    scrolledToCurrent: window.showsCurrent,
    headings: _headings(rows, reading),
    queuedCount: reading.followingCount,
    queuedLength: _lengthOf(reading.toCome),
    canClear: reading.toCome?.added != null,
    queueId: window.sessionId,
    waitingFrom: reading.waitingFrom,
  );
}

List<QueueRow> _rows(QueueRowsWindow window, QueueReading reading) {
  // The stored place wins: the player hears of a change of the order later.
  final current = window.currentPlayPosition ?? reading.currentPlayPosition;
  return [
    for (final entry in window.entries)
      _row(entry, entry.playPosition - current, reading),
  ];
}

/// [number] is how far the entry is behind the current one.
QueueRow _row(QueueTrackEntry entry, int number, QueueReading reading) {
  final track = entry.track;
  return QueueRow(
    entryId: entry.itemId,
    stage: switch (number) {
      < 0 => QueueRowStage.played,
      0 => QueueRowStage.current,
      _ => QueueRowStage.toCome,
    },
    number: number > 0 ? number : null,
    title: trackTitleOrUnknown(track.title),
    artist: track.artist,
    coverArtId: track.coverArtId,
    length: durationOfSeconds(track.duration),
    isAddedByHand: entry.queueType == QueueItemTypes.manual,
    canPlay: reading.codecs.availabilityOf([
      track,
    ], offline: reading.onlyDownloadsPlay).canPlay,
  );
}

/// Shuffle turned off, or a step back, can leave tracks added by hand between
/// those of the source.
List<QueueHeading> _headings(List<QueueRow> rows, QueueReading reading) {
  final added = _addedHeading(reading);
  final source = _sourceHeading(reading);
  return [
    for (final (index, row) in rows.indexed)
      if (row.number case final number?)
        if (number == 1 ||
            index > 0 && rows[index - 1].isAddedByHand != row.isAddedByHand)
          if (row.isAddedByHand ? added : source case final text?)
            QueueHeading(text, index: index),
  ];
}

String? _addedHeading(QueueReading reading) => switch (reading.toCome?.added) {
  final added? => 'Added by you (${formatCount(added.count)})',
  null => null,
};

String? _sourceHeading(QueueReading reading) {
  final source = reading.toCome?.source;
  final origin = reading.origin;
  if (source == null || origin == null) return null;
  final order = queueOrderName(isShuffled: reading.isShuffled);
  return 'From ${origin.name} · $order (${formatCount(source.count)})';
}

/// Null when it is not known of every track.
Duration? _lengthOf(TracksToCome? toCome) {
  if (toCome == null) return null;
  var seconds = 0.0;
  for (final group in [toCome.added, toCome.source].nonNulls) {
    final length = group.seconds;
    if (length == null) return null;
    seconds += length;
  }
  return durationOfSeconds(seconds);
}
