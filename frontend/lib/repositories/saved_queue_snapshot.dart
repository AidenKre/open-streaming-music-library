import 'package:frontend/repositories/queue_repository.dart';

extension SavedQueueSnapshot on QueueRepository {
  /// The queue that the next start goes back to. Null when there is none, or
  /// none of its tracks is left.
  Future<QueueSessionSnapshot?> getSavedSnapshot() async {
    final saved = await getActiveSessionSnapshot();
    return saved?.currentItem == null ? null : saved;
  }
}
