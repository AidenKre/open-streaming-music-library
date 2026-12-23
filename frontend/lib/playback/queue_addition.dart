import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// What an enqueue at [position] added to the running queue [sessionId]: the
/// entries [itemIds], while [playingTitle] was playing.
Future<QueueAddition> describeQueueAddition(
  QueueRepository queue,
  int sessionId,
  List<int> itemIds,
  EnqueuePosition position, {
  required String? playingTitle,
}) async {
  final only = itemIds.length == 1
      ? await queue.getTrackForItem(sessionId, itemIds.single)
      : null;
  final title = only?.track.title;
  return switch (position) {
    EnqueuePosition.next => PlaysNext(
      PlayNextReceipt(sessionId: sessionId, itemIds: itemIds),
      title: title,
      playingTitle: playingTitle,
    ),
    EnqueuePosition.end => AddedToQueue(count: itemIds.length, title: title),
  };
}
