import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_actions.dart';

import '../helpers/recording_queue_player.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

PlayNextReceipt _receipt(List<int> itemIds) =>
    PlayNextReceipt(sessionId: 4, itemIds: itemIds);

void main() {
  _sentenceTests();
  _repeatOneTests();
  _failedAddTests();
  _undoTests();
}

void _sentenceTests() {
  for (final (label, addition, message, detail, action)
      in <(String, QueueAddition, String, String?, String?)>[
        (
          'a Play next of one track',
          PlaysNext(_receipt([7]), title: 'Teardrop', playingTitle: 'Angel'),
          '“Teardrop” plays next.',
          'After “Angel”.',
          'Undo',
        ),
        (
          'a Play next of several tracks',
          PlaysNext(_receipt([7, 8, 9]), playingTitle: 'Angel'),
          '3 tracks play next.',
          'After “Angel”.',
          'Undo',
        ),
        (
          'a Play next behind a track without a title',
          PlaysNext(_receipt([7]), title: 'Teardrop'),
          '“Teardrop” plays next.',
          null,
          'Undo',
        ),
        (
          'a Play next of one track without a title',
          PlaysNext(_receipt([7]), playingTitle: 'Angel'),
          '1 track plays next.',
          'After “Angel”.',
          'Undo',
        ),
        (
          'an Add to queue of one track',
          const AddedToQueue(count: 1, title: 'Teardrop'),
          '“Teardrop” added to the queue.',
          null,
          null,
        ),
        (
          'an Add to queue of several tracks',
          const AddedToQueue(count: 12),
          '12 tracks added to the queue.',
          null,
          null,
        ),
        (
          'an Add to queue of one track without a title',
          const AddedToQueue(count: 1),
          '1 track added to the queue.',
          null,
          null,
        ),
      ]) {
    test('the toast after $label', () {
      final toast = playbackOutcomeToast(
        Accepted(4, addition: addition),
        tryAgain: () {},
        undo: (_) {},
      )!;
      expect(
        (toast.message, toast.detail, toast.action?.label),
        (message, detail, action),
      );
    });
  }
}

void _undoTests() {
  test('Undo hands over the receipt of its own Play next and does not try '
      'again', () {
    final undone = <PlayNextReceipt>[];
    var triedAgain = 0;
    final toast = playbackOutcomeToast(
      Accepted(4, addition: PlaysNext(_receipt([9, 7]), playingTitle: 'Angel')),
      tryAgain: () => triedAgain++,
      undo: undone.add,
    )!;
    expect(undone, isEmpty);

    toast.action!.onPressed();
    expect(undone, [
      _receipt([9, 7]),
    ]);
    expect(triedAgain, 0);
  });
}

void _repeatOneTests() {
  test('a Play next with Repeat one on says when the tracks play', () {
    for (final (ids, title, message) in [
      ([7], 'Teardrop', '“Teardrop” plays once Repeat one is off.'),
      ([7, 8], null, '2 tracks play once Repeat one is off.'),
    ]) {
      final toast = playbackOutcomeToast(
        Accepted(
          1,
          addition: PlaysNext(
            _receipt(ids),
            title: title,
            playingTitle: 'Angel',
            waitsForRepeatOne: true,
          ),
        ),
        tryAgain: () {},
        undo: (_) {},
      )!;
      expect((toast.message, toast.detail), (message, 'After “Angel”.'));
    }
  });
}

void _failedAddTests() {
  test('a failed Add to queue says so, and a failed Play still says that '
      'playback could not start', () async {
    final db = testDatabase();
    final container = testContainer(
      db: db,
      overrides: [queuePlayerProvider.overrideWith(RecordingQueuePlayer.new)],
    );
    final requests = container.read(playbackRequestsProvider);

    for (final (request, message) in <(PlaybackRequest, String)>[
      (
        EnqueueOnceRead(() async => throw StateError('disk')),
        "Couldn't add to the queue.",
      ),
      (
        PlayOnceRead(() async => throw StateError('disk')),
        "Couldn't start playback.",
      ),
    ]) {
      final outcome = await requests.submit(request);
      expect(playbackOutcomeMessage(outcome), message);
    }
  });
}
