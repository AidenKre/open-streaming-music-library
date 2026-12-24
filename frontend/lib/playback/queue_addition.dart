import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// What an enqueue at [position] added to the running queue [sessionId]: the
/// entries [itemIds], behind the playing entry [playingItemId].
Future<QueueAddition> describeQueueAddition(
  QueueRepository queue,
  int sessionId,
  List<int> itemIds,
  EnqueuePosition position, {
  required int playingItemId,
}) async {
  Future<String?> titleOf(int itemId) async =>
      (await queue.getTrackForItem(sessionId, itemId))?.track.title;
  final title = itemIds.length == 1 ? await titleOf(itemIds.single) : null;
  return switch (position) {
    EnqueuePosition.next => PlaysNext(
      PlayNextReceipt(sessionId: sessionId, itemIds: itemIds),
      title: title,
      playingTitle: await titleOf(playingItemId),
    ),
    EnqueuePosition.end => AddedToQueue(count: itemIds.length, title: title),
  };
}
