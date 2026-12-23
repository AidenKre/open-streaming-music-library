import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/running_queue.dart';

class _PageViewModel extends ViewModel<bool> {
  late final runner = LibraryActionRunner(
    () => ref,
    onBusy: (busy) => state = busy,
  );

  @override
  bool build() => runner.busy;
}

final _pageProvider = NotifierProvider.autoDispose<_PageViewModel, bool>(
  _PageViewModel.new,
);

List<ToastMessage> _toasts(RunningQueue queue) => [
  for (final queued in queue.container.read(effectsQueueProvider))
    (queued.effect as ToastEffect).toast,
];

Future<LibraryScope> _tracks(RunningQueue queue, List<String> uuids) async =>
    TracksScope([for (final uuid in uuids) await queue.fixture.track(uuid)]);

void main() {
  _toastTests();
  _failureTests();
  _endedTests();
}

void _toastTests() {
  test('Undo in the toast takes the tracks out again after the page has '
      'gone', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');
    final scope = await _tracks(queue, ['x', 'y']);
    final page = queue.container.listen(_pageProvider, (_, _) {});
    await queue.container
        .read(_pageProvider.notifier)
        .runner
        .run((actions) => actions.playNext(scope));
    page.close();
    await queue.container.pump();
    expect(queue.container.exists(_pageProvider), isFalse);
    expect(await queue.uuids(), ['a', 'x', 'y', 'b']);
    final toast = _toasts(queue).single;
    expect(
      (toast.message, toast.detail),
      ('2 tracks play next.', 'After “Track a”.'),
    );

    await queue.shownAfter(
      toast.action!.onPressed,
      (state) => state.queue.totalCount == 2,
    );
    expect(await queue.uuids(), ['a', 'b']);
    expect(_toasts(queue), [toast], reason: 'an Undo that worked is silent');
  });
}

void _failureTests() {
  test('an Undo that cannot be stored leaves the queue as it was and says so '
      'once; a later one works', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y', 'z']);
    await queue.start(['a', 'b'], at: 'a');
    final receipt = await queue.playNext(['x', 'y', 'z']);
    final actions = queue.container.read(libraryActionsProvider);
    final stored = await queue.stored();
    final loaded = queue.engine.loadedItemIds;
    final sound = queue.sound();
    await queue.refuseRemovalOf(receipt.itemIds[1]);

    await actions.undoPlayNext(receipt);
    expect(await queue.stored(), stored);
    expect(queue.engine.loadedItemIds, loaded);
    expect(queue.sound(), sound);
    expect(queue.state.queue.totalCount, 5);
    const failed = ToastMessage("Couldn't undo. The tracks stay in the queue.");
    expect(_toasts(queue), [failed]);

    await queue.allowRemovals();
    await actions.undoPlayNext(receipt);
    expect(await queue.uuids(), ['a', 'b']);
    expect(_toasts(queue), [failed]);
  });

  test('a failed Undo of one track speaks of one track', () async {
    final queue = await RunningQueue.create(['a', 'x']);
    await queue.start(['a'], at: 'a');
    final receipt = await queue.playNext(['x']);
    await queue.refuseRemovalOf(receipt.itemIds.single);

    await queue.container.read(libraryActionsProvider).undoPlayNext(receipt);
    expect(_toasts(queue), const [
      ToastMessage("Couldn't undo. The track stays in the queue."),
    ]);
  });

  test('an Undo that was stored says nothing of a read that fails after it, '
      'and reports it', () async {
    final queue = await RunningQueue.create(['a', 'b', 'x', 'y']);
    await queue.start(['a', 'b'], at: 'a');
    final receipt = await queue.playNext(['x', 'y']);
    final sound = queue.sound();
    final issue = queue.container.read(playbackIssueBusProvider).issues.first;
    queue.failMetadataReadAfterRemoval();

    await queue.container.read(libraryActionsProvider).undoPlayNext(receipt);
    expect(await issue, isA<PlaybackTaskFailed>());
    expect(await queue.uuids(), ['a', 'b']);
    expect(queue.engine.loadedItemIds, await queue.itemIds());
    expect(queue.sound(), sound);
    expect(_toasts(queue), isEmpty);
  });
}

void _endedTests() {
  test('an Undo pressed after the session has ended does nothing', () async {
    final queue = await RunningQueue.create(['a', 'x']);
    await queue.start(['a'], at: 'a');
    final receipt = await queue.playNext(['x']);
    final sessionId = queue.state.queue.sessionId!;
    final actions = queue.container.read(libraryActionsProvider);
    queue.container.dispose();

    await actions.undoPlayNext(receipt);
    expect(
      [
        for (final e in await queue.repo.getPlaybackEntries(sessionId))
          e.uuidId,
      ],
      ['a', 'x'],
    );
  });
}
