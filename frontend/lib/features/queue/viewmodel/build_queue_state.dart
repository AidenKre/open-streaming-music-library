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
    queuedCount: reading.followingCount,
    queuedLength: _lengthOf(reading.toCome),
    queueId: window.sessionId,
    waitingFrom: reading.waitingFrom,
  );
}

List<QueueRow> _rows(QueueRowsWindow window, QueueReading reading) {
  // The stored place wins: the player hears of a change of the order later.
  final current = window.currentPlayPosition ?? reading.currentPlayPosition;
  final entries = window.entries;
  final canPlay = [
    for (final entry in entries)
      reading.codecs.availabilityOf([
        entry.track,
      ], offline: reading.onlyDownloadsPlay).canPlay,
  ];
  // Rows that begin further down cannot tell what plays next.
  final first = entries.indexWhere((it) => it.playPosition == current + 1);
  final next = first < 0 ? -1 : canPlay.indexOf(true, first);
  final added = _addedHeading(reading);
  final source = _sourceHeading(reading);
  return [
    for (final (index, entry) in entries.indexed)
      _row(
        entry,
        number: entry.playPosition - current,
        heading: _beginsGroup(entries, index, current)
            ? (_isAddedByHand(entry) ? added : source)
            : null,
        isNext: index == next,
        canPlay: canPlay[index],
      ),
  ];
}

/// Shuffle turned off, or a step back, can leave tracks added by hand between
/// those of the source.
bool _beginsGroup(List<QueueTrackEntry> entries, int index, int current) {
  final number = entries[index].playPosition - current;
  return number == 1 ||
      number > 1 &&
          index > 0 &&
          _isAddedByHand(entries[index - 1]) != _isAddedByHand(entries[index]);
}

bool _isAddedByHand(QueueTrackEntry entry) =>
    entry.queueType == QueueItemTypes.manual;

/// [number] is how far the entry is behind the current one.
QueueRow _row(
  QueueTrackEntry entry, {
  required int number,
  required String? heading,
  required bool isNext,
  required bool canPlay,
}) {
  final track = entry.track;
  return QueueRow(
    entryId: entry.itemId,
    heading: heading,
    isCurrent: number == 0,
    isNext: isNext,
    number: number > 0 ? number : null,
    title: trackTitleOrUnknown(track.title),
    artist: track.artist,
    coverArtId: track.coverArtId,
    length: durationOfSeconds(track.duration),
    isAddedByHand: _isAddedByHand(entry),
    canPlay: canPlay,
  );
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
