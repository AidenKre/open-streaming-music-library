import 'dart:math' show Random;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';

import '../helpers/running_queue.dart';

void main() {
  _pickedListTest();
  _wholeListTest();
}

const _tenTracks = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j'];

/// Shuffle is on, drawing from a fixed random start value, and nothing plays
/// yet. The library got its tracks in the opposite order of their titles.
Future<RunningQueue> _shuffling() async {
  final queue = await RunningQueue.create(
    _tenTracks.reversed.toList(),
    random: Random(50),
  );
  await queue.player.toggleShuffle();
  return queue;
}

void _pickedListTest() {
  test('a picked list started at its third track plays the first three as '
      'picked and the rest shuffled', () async {
    final queue = await _shuffling();
    const picked = ['j', 'b', 'h', 'd', 'f', 'e', 'g', 'c', 'i', 'a'];
    await queue.submit(const PlayList(picked, 2, ListSource('search')));
    expect(queue.shown, ('h', Duration.zero, true));
    expect((await queue.uuids()).join(), 'jbhgcdaefi');
  });
}

void _wholeListTest() {
  test('the whole library started at its third track plays the first three '
      'in its order and the rest shuffled', () async {
    final queue = await _shuffling();
    final outcome = await queue.container
        .read(libraryActionsProvider)
        .playFrom(
          ListQuery(kind: MediaKind.tracks),
          await queue.fixture.track('c'),
        );
    expect(outcome, isA<Accepted>());
    expect(queue.shown, ('c', Duration.zero, true));
    expect((await queue.uuids()).join(), 'abcghdjfei');
  });
}
