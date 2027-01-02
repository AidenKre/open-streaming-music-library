import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:riverpod/riverpod.dart';

import 'fake_session_service.dart';
import 'stub_track_sync.dart';

/// Ends the held sync [sync] in one of the ways a sync can end.
typedef SyncEnd = void Function(Completer<SyncLine?> sync);

/// Every way a sync can end, each with the words for it in a test name.
final syncEnds = <(String, SyncEnd)>[
  ('well', (sync) => sync.complete(const NoSyncLine())),
  ('with a failure', (sync) => sync.complete(const SyncFailedLine())),
  ('with an error', (sync) => sync.completeError(StateError('no server'))),
];

/// Expects two presses of a page's refresh to start one sync and to be over
/// once [end] has ended it, and a later press to start another. A page that can
/// reach [session] starts no sync through it.
Future<void> expectRefreshLastsAsItsSync(
  Future<void> Function() press,
  SyncEnd end, {
  required ProviderContainer container,
  required RecordingTrackSync sync,
  FakeSessionService? session,
}) async {
  final ended = <String>[];
  final presses = [
    for (final which in ['first', 'second'])
      press().then((_) => ended.add(which)),
  ];
  await container.pump();
  expect(sync.userSyncs, hasLength(1));
  expect(ended, isEmpty);

  end(sync.userSyncs.single);
  await Future.wait(presses);
  expect(ended, ['first', 'second']);
  expect(session?.syncs ?? 0, 0);

  final next = press();
  expect(sync.userSyncs, hasLength(2));
  sync.userSyncs.last.complete(const NoSyncLine());
  await next;
}
