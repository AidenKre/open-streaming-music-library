// The ids of the deletion jobs the server lists as unfinished, for the record
// pruning: every page is read, and an answer that cannot be trusted is null,
// never an empty set.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';

import '../../helpers/delete_jobs_harness.dart';

DeletionJobSummaryDto _summary(String op, String status) =>
    DeletionJobSummaryDto.fromJson({
      'operation_uuid': op,
      'created_at': 10,
      'status': status,
      'item_count': 1,
      'state_counts': {status == 'accepted' ? 'pending' : 'deleted': 1},
    });

void main() {
  late DeleteJobsHarness h;

  setUp(() async {
    h = await DeleteJobsHarness.create();
    await h.verify();
  });

  tearDown(() => h.dispose());

  test('returns the listed operation uuids over several pages', () async {
    final all = [
      for (var i = 0; i < 230; i++) _summary('live-$i', 'accepted'),
    ];
    h.api.onListJobs = (after, limit) async {
      final start = after == null ? 0 : int.parse(after);
      final end = (start + limit!).clamp(0, all.length);
      return DeletionJobPageDto(
        jobs: all.sublist(start, end),
        nextAfter: end < all.length ? '$end' : null,
      );
    };

    expect(await h.manager.unfinishedJobIds(), {
      for (var i = 0; i < 230; i++) 'live-$i',
    });
    expect(h.api.callsOf('listJobs'), [
      'listJobs null',
      'listJobs 100',
      'listJobs 200',
    ]);
    expect(h.api.callsOf('getJob'), isEmpty);
  });

  test('is null offline, and asks nothing', () async {
    h.api.onListJobs = (after, limit) async =>
        DeletionJobPageDto(
          jobs: [_summary('live-1', 'accepted')],
          nextAfter: null,
        );
    h.offline = true;

    expect(await h.manager.unfinishedJobIds(), isNull);
    expect(h.api.callsOf('listJobs'), isEmpty);
  });

  test('is null when a page cannot be read', () async {
    h.api.onListJobs = (after, limit) async => after == null
        ? DeletionJobPageDto(
            jobs: [_summary('live-1', 'accepted')],
            nextAfter: 'next',
          )
        : throw ApiException(500, 'server error');

    expect(await h.manager.unfinishedJobIds(), isNull);
    expect(h.api.callsOf('listJobs'), ['listJobs null', 'listJobs next']);
  });

  test('is null on a cursor the server repeats', () async {
    h.api.onListJobs = (after, limit) async => DeletionJobPageDto(
      jobs: [_summary('live-1', 'accepted')],
      nextAfter: 'same',
    );

    expect(await h.manager.unfinishedJobIds(), isNull);
    expect(h.api.callsOf('listJobs'), ['listJobs null', 'listJobs same']);
  });

  test('is null while the sign-in is not verified, and asks nothing', () async {
    final unverified = await DeleteJobsHarness.create();
    addTearDown(unverified.dispose);
    unverified.api.onListJobs = (after, limit) async => DeletionJobPageDto(
      jobs: [_summary('live-1', 'accepted')],
      nextAfter: null,
    );

    expect(await unverified.manager.unfinishedJobIds(), isNull);
    expect(unverified.api.callsOf('listJobs'), isEmpty);
  });
}
