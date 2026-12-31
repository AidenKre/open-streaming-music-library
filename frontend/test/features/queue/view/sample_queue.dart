import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';

import 'queue_stage.dart' show entryAt, queueOf;

/// The queue of the approved pages.
final sampleQueue = sampleQueueOf([
  sampleLibrary.playing,
  ...sampleLibrary.queue,
], current: 0);

/// The queue of [tracks] with the one at [current] playing, in the headings of
/// the approved pages. It stands at that one unless [place] says otherwise.
QueueState sampleQueueOf(
  List<TrackUI> tracks, {
  required int current,
  bool Function(TrackUI track)? canPlay,
  LoadStatus afterStatus = const ReadyStatus(),
  int queuedCount = 7,
  Duration queuedLength = const Duration(minutes: 28),
  QueuePlace? place,
}) {
  bool isAdded(int index) =>
      index > current && sampleLibrary.addedByListener.contains(tracks[index]);
  final added = [
    for (var index = 0; index < tracks.length; index++)
      if (isAdded(index)) index,
  ];
  final source = [
    for (var index = current + 1; index < tracks.length; index++)
      if (!isAdded(index)) index,
  ];
  final next = [
    for (var index = current + 1; index < tracks.length; index++)
      if (canPlay?.call(tracks[index]) ?? true) index,
  ].firstOrNull;
  return queueOf(
    [
      for (final (index, track) in tracks.indexed)
        QueueRow(
          entryId: entryAt(index),
          heading: added.isNotEmpty && index == added.first
              ? 'Added by you (${added.length})'
              : source.isNotEmpty && index == source.first
              ? 'From Salt and Signal · shuffled (${source.length})'
              : null,
          isCurrent: index == current,
          isNext: index == next,
          number: index > current ? index - current : null,
          title: track.title!,
          artist: track.artist,
          coverArtId: track.albumId! - 1,
          length: Duration(seconds: track.duration!.round()),
          isAddedByHand: isAdded(index),
          canPlay: canPlay?.call(track) ?? true,
        ),
    ],
    place: place ?? QueuePlace(current, 0),
    afterStatus: afterStatus,
    queuedCount: queuedCount,
    queuedLength: queuedLength,
  );
}

/// The covers of [state] and of what plays.
Set<int> coversOfQueue(QueueState state) => {
  0,
  for (final row in state.rows) ?row.coverArtId,
};
