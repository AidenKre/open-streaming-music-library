import 'dart:math';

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

  /// The events that a post acknowledged, by UUID, in the order they came.
  final _taken = <String, HistoryEventPayload>{};

  /// The revision each of [_taken] got when it was first read.
  final _revisions = <String, int>{};

  /// For [onChanges]: serves what the posts were acknowledged for, as a
  /// server that holds it does. An event gets a revision above [after] when
  /// it is first read, so a test may have served other pages before.
  Future<HistoryPage> readBack(int after, int limit) async {
    var latest = _revisions.values.fold(after, max);
    final events = [
      for (final MapEntry(key: uuid, value: event) in _taken.entries)
        if ((_revisions[uuid] ??= ++latest) > after)
          HistoryServerEvent(
            payload: event,
            revision: _revisions[uuid]!,
            receivedAt: 9,
          ),
    ];
    return HistoryPage(
      events: events.take(limit).toList(),
      nextCursor: events.length > limit ? events[limit - 1].revision : null,
      latestRevision: latest,
    );
  }

  /// The event UUIDs of each posted batch, in order.
  List<List<String>> get postedUuids => [for (final b in posts) b.eventUuids];

  @override
  Future<Object?> post(HistoryUploadBatch batch) async {
    posts.add(batch);
    final answer = onPost;
    if (answer == null) throw StateError('unexpected POST /history');
    final acknowledged = await answer(batch);
    if (acknowledged is List) {
      for (final event in batch.events) {
        if (acknowledged.contains(event.eventUuid)) {
          _taken[event.eventUuid] = event;
        }
      }
    }
    return acknowledged;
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
