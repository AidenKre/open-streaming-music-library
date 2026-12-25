import 'package:frontend/api/history_api.dart';
import 'package:frontend/models/history_event.dart';

/// A scriptable /history server. [post] records the exact batch in [posts]
/// and [changes] records the cursor and limit asked for in [changeRequests],
/// each before its own callback answers. A call whose callback the test did
/// not set fails: nothing is acknowledged or served by default.
class FakeHistoryApi implements HistoryApi {
  FakeHistoryApi({this.onPost, this.onChanges});

  /// Answers a post with the raw `acknowledged` value.
  Future<Object?> Function(HistoryUploadBatch batch)? onPost;

  /// Answers a page read (its `servedBy` is the page's own).
  Future<HistoryPage> Function(int after, int limit)? onChanges;

  final posts = <HistoryUploadBatch>[];
  final changeRequests = <({int after, int limit})>[];

  /// The start mark sent with each of [changeRequests]; null: none was sent.
  final startMarks = <String?>[];

  /// The event UUIDs of each posted batch, in order.
  List<List<String>> get postedUuids => [for (final b in posts) b.eventUuids];

  @override
  Future<Object?> post(HistoryUploadBatch batch) async {
    posts.add(batch);
    final answer = onPost;
    if (answer == null) throw StateError('unexpected POST /history');
    return answer(batch);
  }

  @override
  Future<HistoryPage> changes({
    required int after,
    String? startMark,
    int limit = 200,
  }) async {
    startMarks.add(startMark);
    changeRequests.add((after: after, limit: limit));
    final answer = onChanges;
    if (answer == null) throw StateError('unexpected GET /history/changes');
    return answer(after, limit);
  }
}
