import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/library_shuffle.dart';

import '../../helpers/queued_toasts.dart';
import '../../helpers/short_timers.dart';
import 'home_harness.dart';

void main() {
  _shuffleTests();
  _offTests();
}

void _shuffleTests() {
  group('Shuffle library', () {
    test(
      'Shuffle library takes the whole library with the filter on, once while '
      'the queue is made',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.commands.pressDownloadedChip();
        await h.shows(
          (state) =>
              state.isDownloadedOnly &&
              state.shuffleLibrary?.label == 'Shuffle library',
        );
        final start = Completer<void>();
        h.actions.startGate = start.future;
        h.commands
          ..pressShuffleLibrary()
          ..pressShuffleLibrary();
        await h.shows((state) => state.shuffleLibrary!.isBusy);
        expect(h.actions.calls, ['shuffleList']);
        expect(h.actions.lists, [wholeLibrary]);
        start.complete();
        await h.shows((state) => !state.shuffleLibrary!.isBusy);
      }),
    );

    test(
      'offline it is Shuffle downloaded, and a refused start is told',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(offline: true);
        await h.shows(
          (state) => state.shuffleLibrary?.label == 'Shuffle downloaded',
        );
        h.actions.scopeOutcome = const RejectedEmpty();
        h.commands.pressShuffleLibrary();
        await h.reaches(h.actions.calls, 1);
        await h.shows((state) => !state.shuffleLibrary!.isBusy);
        expect(h.actions.lists, [wholeLibrary]);
        expect(queuedToasts(h.container).map((toast) => toast.message), [
          'Nothing to play here right now.',
        ]);
      }),
    );
  });
}

void _offTests() {
  group('no Shuffle library', () {
    test(
      'without a track there is no Shuffle library',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(isEmpty: true);
        await h.shows((state) => state.trackCount == 0);
        expect(h.state.shuffleLibrary, isNull);
        h.commands.pressShuffleLibrary();
        expect(h.actions.calls, isEmpty);
      }),
    );

    test(
      'offline without downloads the button is off',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(offline: true, onDevice: const {});
        await h.shows((state) => state.shuffleLibrary?.offReason != null);
        h.commands.pressShuffleLibrary();
        expect(h.actions.calls, isEmpty);
      }),
    );
  });
}
