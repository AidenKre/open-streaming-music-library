import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/top_bar/top_bar_viewmodel.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../helpers/queued_toasts.dart';
import 'top_bar_harness.dart';

void main() {
  _countTests();
  _wordTests();
  _offTests();
  _startTests();
}

const _shuffleLibrary = LibraryShuffle(label: 'Shuffle library');
const _shuffleDownloaded = LibraryShuffle(label: 'Shuffle downloaded');

void _countTests() {
  test(
    'the number of tracks is left out until the library was synced '
    'completely once, and then follows it, also through the next sync',
    () async {
      final h = await TopBarHarness.create(isSynced: false);
      await h.showsAll(
        const TopBarState(isOffline: false, shuffle: _shuffleLibrary),
      );

      await h.syncLibrary();
      await h.shows((state) => state.trackCount == 3);
      await h.addTrack('d');
      await h.shows((state) => state.trackCount == 4);
      await h.syncLibrary();
      await h.removeFromLibrary(['a', 'd']);
      await h.shows((state) => state.trackCount == 2);

      expect(h.shownCounts, [null, 3, 4, 2]);
    },
  );

  test('a library without tracks offers no shuffle, online or offline, and the '
      'first track brings it', () async {
    final h = await TopBarHarness.create(tracks: const [], canPlay: false);
    await h.showsAll(const TopBarState(isOffline: false, trackCount: 0));
    h.goOffline();
    await h.showsAll(const TopBarState(isOffline: true));
    h.commands.pressShuffle();
    h.goOnline();

    h.canPlay = true;
    await h.addTrack('a');
    await h.showsAll(
      const TopBarState(
        isOffline: false,
        trackCount: 1,
        shuffle: _shuffleLibrary,
      ),
    );
    expect(h.actions.calls, isEmpty);
  });
}

const _online = TopBarState(
  isOffline: false,
  trackCount: 3,
  shuffle: _shuffleLibrary,
);
const _offline = TopBarState(isOffline: true, shuffle: _shuffleDownloaded);

void _wordTests() {
  test('going offline changes the words and leaves the number out, and coming '
      'back undoes both', () async {
    final h = await TopBarHarness.create();
    await h.showsAll(_online);

    h.goOffline();
    await h.showsAll(_offline);
    h.goOnline();
    await h.showsAll(_online);
  });

  test('a blocked server counts as offline', () async {
    final h = await TopBarHarness.create();
    await h.showsAll(_online);

    h.isServerBlocked = true;
    await h.showsAll(_offline);
    h.isServerBlocked = false;
    await h.showsAll(_online);
  });
}

void _offTests() {
  test('offline the button is off, with the reason, only once it is known that '
      'nothing plays, and until something does', () async {
    final h = await TopBarHarness.create(offline: true, canPlay: null);
    await h.showsAll(_offline);

    h.canPlay = false;
    await h.showsAll(
      const TopBarState(
        isOffline: true,
        shuffle: LibraryShuffle(
          label: 'Shuffle downloaded',
          offReason: 'Nothing here plays offline.',
        ),
      ),
    );
    h.commands.pressShuffle();
    await h.container.pump();
    expect(h.actions.calls, isEmpty);

    h.canPlay = true;
    await h.showsAll(_offline);
    await h.shuffle();
  });
}

void _startTests() {
  test('while the queue is made the button is busy, also when the app goes '
      'offline meanwhile, and starts nothing more', () async {
    final h = await TopBarHarness.create();
    await h.shows((state) => state.shuffle != null);
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands
      ..pressShuffle()
      ..pressShuffle();
    await h.shows((state) => state.shuffle!.isBusy);

    h.goOffline();
    await h.showsAll(
      const TopBarState(
        isOffline: true,
        shuffle: LibraryShuffle(label: 'Shuffle downloaded', isBusy: true),
      ),
    );
    h.commands.pressShuffle();
    expect(h.actions.calls, ['shuffleList']);

    gate.complete();
    await h.shows((state) => !state.shuffle!.isBusy);
    await h.shuffle();
    expect(h.actions.calls, ['shuffleList', 'shuffleList']);
  });

  for (final (name, outcome, sentences) in [
    ('that went through', const Accepted(1), const <String>[]),
    (
      'that was refused',
      const RejectedUnplayableOffline(isOffline: true),
      ['Nothing here plays offline.'],
    ),
    ('that failed', Failed(StateError('disk')), ["Couldn't start playback."]),
  ]) {
    test('a start $name tells ${sentences.firstOrNull ?? 'nothing'}, and the '
        'button is on again', () async {
      final h = await TopBarHarness.create();
      await h.shows((state) => state.shuffle != null);
      h.actions.scopeOutcome = outcome;

      await h.shuffle();
      expect([
        for (final toast in queuedToasts(h.container)) toast.message,
      ], sentences);
      await h.shuffle();
    });
  }
}
