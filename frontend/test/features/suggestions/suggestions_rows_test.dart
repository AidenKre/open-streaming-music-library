// Which row of a suggestion rail goes, and what takes its place, when a track
// starts or leaves the library.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';

import '../../helpers/run_async_until.dart';
import 'suggestions_harness.dart';

const _ofArtists = SuggestionsHarness.firstOfArtists;

void main() {
  _replaceTests();
  _duringReplaceTests();
  _lastRowTests();
  _tapTests();
  _heardTests();
  _deletedTests();
  _manyStepsTest();
}

void _replaceTests() {
  test('a track that starts elsewhere has the next pick in its place, and none '
      'that was replaced comes back', () async {
    final h = await SuggestionsHarness.opened();
    await h.startElsewhere(oldId(5));
    await h.showsNames({
      rediscover: [...old(1, 4), 'Old 21', ...old(6, 20)],
      moreFromArtists: _ofArtists,
    });
    await h.startElsewhere(oldId(7));
    await h.showsNames({
      rediscover: [...old(1, 4), 'Old 21', 'Old 06', 'Old 22', ...old(8, 20)],
      moreFromArtists: _ofArtists,
    });
    // There is no other left.
    await h.startElsewhere(oldId(8));
    await h.showsNames({
      rediscover: [...old(1, 4), 'Old 21', 'Old 06', 'Old 22', ...old(9, 20)],
      moreFromArtists: _ofArtists,
    });
    await h.startElsewhere('m9');
    await h.showsNames({
      rediscover: [...old(1, 4), 'Old 21', 'Old 06', 'Old 22', ...old(9, 20)],
      moreFromArtists: ['Cedar', 'Dune', 'Birch'],
    });
    expect(h.loads, 1);
  });

  test('a track that starts and ends while the rails are not drawn is replaced '
      'too', () async {
    final h = await SuggestionsHarness.opened();
    h.leave();
    await turnsUntil(
      () => h.reads.openUuidWatches == 0,
      reason: 'the end of the watch',
    );
    await h.startElsewhere(oldId(5));
    await h.container.pump();
    await h.startElsewhere('p2');
    await h.container.pump();
    h.listen();
    await h.showsNames({
      rediscover: [...old(1, 4), 'Old 21', ...old(6, 20)],
      moreFromArtists: _ofArtists,
    });
    expect(h.loads, 1);
  });

  test('a replacement that cannot be read leaves its row out and offers Try '
      'again', () async {
    final h = await SuggestionsHarness.opened();
    h.reads.areTracksByIdFailing = true;
    await h.startElsewhere(oldId(5));
    final state = await h.showsNames({
      rediscover: [...old(1, 4), ...old(6, 20)],
      moreFromArtists: _ofArtists,
    });
    expect(state.of(rediscover)!.updateStatus, isA<ErrorStatus>());
    expect(state.of(moreFromArtists)!.updateStatus, const ReadyStatus());

    h
      ..reads.areTracksByIdFailing = false
      ..commands.retry();
    await h.showsNames({
      rediscover: [...old(1, 4), ...old(6, 21)],
      moreFromArtists: _ofArtists,
    });
  });
}

void _heardTests() {
  test('a track that was heard without being shown is no replacement, nor is '
      'the one that played when the picks were taken', () async {
    final h = await SuggestionsHarness.opened(oldTracks: 24);
    await h.startElsewhere(oldId(21));
    await h.container.pump();
    await h.startElsewhere(oldId(5));
    await h.showsNames({
      rediscover: [...old(1, 4), 'Old 22', ...old(6, 20)],
      moreFromArtists: _ofArtists,
    });
    await h.startElsewhere(oldId(23));
    await h.container.pump();
    h.commands.takeNewPicks();
    await turnsUntil(() => h.loads == 2, reason: 'new picks');
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});
    for (final (n, instead) in [(1, 'Old 21'), (2, 'Old 22'), (3, 'Old 24')]) {
      await h.startElsewhere(oldId(n));
      await h.shows((state) => state.names[rediscover]![n - 1] == instead);
    }
  });
}

void _duringReplaceTests() {
  test('a replacement that fails while new picks are read leaves no error '
      'beside them', () async {
    final h = await SuggestionsHarness.opened();
    final gate = Completer<void>();
    h.reads
      ..tracksByIdGate = gate.future
      ..areTracksByIdFailing = true;
    final reads = h.reads.tracksByIdReads.length;
    await h.startElsewhere(oldId(5));
    await turnsUntil(
      () => h.reads.tracksByIdReads.length > reads,
      reason: 'the read of the next pick',
    );
    final loads = h.holdLoads();
    h.commands.takeNewPicks();
    gate.complete();
    await h.shows((state) => state.of(rediscover)!.updateStatus is ErrorStatus);
    h.reads.areTracksByIdFailing = false;
    loads.complete();
    await h.shows((state) => state.of(rediscover)!.updateStatus is ReadyStatus);
  });

  test('two that start one after the other, before the first is replaced, both '
      'go', () async {
    final h = await SuggestionsHarness.opened();
    final gate = Completer<void>();
    h.reads.tracksByIdGate = gate.future;
    final reads = h.reads.tracksByIdReads.length;
    await h.startElsewhere(oldId(5));
    await turnsUntil(
      () => h.reads.tracksByIdReads.length > reads,
      reason: 'the read of the next pick',
    );
    await h.startElsewhere(oldId(7));
    await h.shows((state) => state.rails.first.rows[6].track.isPlaying);
    gate.complete();
    await h.shows(
      (state) => !state.names[rediscover]!.any(
        (name) => name == 'Old 05' || name == 'Old 07',
      ),
    );
    expect(h.state.names[rediscover], [
      ...old(1, 4),
      'Old 21',
      'Old 06',
      'Old 22',
      ...old(8, 20),
    ]);
  });

  test('new picks that come during the read of a replacement stay as they '
      'are', () async {
    final h = await SuggestionsHarness.opened();
    final states = h.recordStates();
    final gate = Completer<void>();
    h.reads.tracksByIdGate = gate.future;
    final reads = h.reads.tracksByIdReads.length;
    await h.startElsewhere(oldId(5));
    await turnsUntil(
      () => h.reads.tracksByIdReads.length > reads,
      reason: 'the read of the next pick',
    );
    h.reads.tracksByIdGate = null;
    h.commands.takeNewPicks();
    final fresh = old(1, 21)..remove(oldTitle(5));
    await h.showsNames({rediscover: fresh, moreFromArtists: _ofArtists});
    gate.complete();
    await h.rename(oldId(21), 'New name');
    await h.shows((state) => state.names[rediscover]!.last == 'New name');
    expect(h.state.names[rediscover], [...fresh.take(19), 'New name']);
    states.forEach(expectWhole);
  });

  test('a replacement that is read while Home goes away is not '
      'shown', () async {
    final h = await SuggestionsHarness.opened();
    final names = h.state.names;
    final gate = Completer<void>();
    h.reads.tracksByIdGate = gate.future;
    final reads = h.reads.tracksByIdReads.length;
    await h.startElsewhere(oldId(5));
    await turnsUntil(
      () => h.reads.tracksByIdReads.length > reads,
      reason: 'the read of the next pick',
    );
    h.commands.setHomeVisible(false);
    gate.complete();
    // The database does this after that read.
    await h.hear(oldId(1));
    await pumpEventQueue();
    expect(h.state.names, names);
  });

  test('a change of the filter during the read of a replacement leaves nothing '
      'to replace', () async {
    final h = await SuggestionsHarness.opened(onDevice: {oldId(9)});
    final replacement = Completer<void>();
    h.reads.tracksByIdGate = replacement.future;
    final reads = h.reads.tracksByIdReads.length;
    await h.startElsewhere(oldId(5));
    await turnsUntil(
      () => h.reads.tracksByIdReads.length > reads,
      reason: 'the read of the next pick',
    );
    h.reads.tracksByIdGate = null;
    final load = h.holdLoads();
    h.commands.setDownloadedOnly(true);
    replacement.complete();
    await turnsUntil(() => h.loads == 2, reason: 'the new picks');
    await h.finishDownload(oldId(10));
    expect(h.state.of(rediscover)!.status, const LoadingStatus());
    load.complete();
    await h.shows(
      (state) => '${state.names[rediscover]}' == '[Old 09, Old 10]',
    );
  });
}

void _lastRowTests() {
  test('a rail whose last track starts goes when there is nothing else to '
      'suggest, and is never empty', () async {
    final h = await SuggestionsHarness.opened(oldTracks: 1);
    final states = h.recordStates();
    await h.startElsewhere(oldId(1));
    await h.showsNames({moreFromArtists: _ofArtists});
    states.forEach(expectWhole);

    await h.startElsewhere('m6');
    h.commands.takeNewPicks();
    await h.shows((state) => state.names[rediscover]?.length == 1);
  });

  test('with the filter on it says that the filter hides the rest', () async {
    final h = await SuggestionsHarness.opened(onDevice: {oldId(4), oldId(9)});
    h.commands.setDownloadedOnly(true);
    await h.shows(
      (state) => '${state.names[rediscover]}' == '[Old 04, Old 09]',
    );
    await h.startElsewhere(oldId(4));
    await h.shows((state) => '${state.names[rediscover]}' == '[Old 09]');
    await h.startElsewhere(oldId(9));
    final state = await h.shows(
      (state) => state.names[rediscover]?.isEmpty ?? true,
    );
    expect(
      state.of(rediscover)?.status,
      const EmptyStatus(message: 'No downloaded suggestions'),
    );
  });

  test('when the next pick cannot be read an empty rail offers Try '
      'again', () async {
    final h = await SuggestionsHarness.opened(oldTracks: 1);
    h.reads.areTracksByIdFailing = true;
    // Cedar has not been read yet, so it cannot come in.
    for (final uuid in ['m9', 'm8', 'm6']) {
      await h.startElsewhere(uuid);
      await h.shows(
        (state) => !(state
            .of(moreFromArtists)!
            .rows
            .any((row) => row.track.id == uuid)),
      );
    }
    expect(
      h.state.of(moreFromArtists)!.status,
      const ErrorStatus(message: "Couldn't load suggestions.", canRetry: true),
    );
  });
}

void _tapTests() {
  test('a row that starts by a tap stays, and is replaced once it starts again '
      'from elsewhere', () async {
    final h = await SuggestionsHarness.opened();
    final names = h.state.names;
    h.commands.tapRow(rediscover, oldId(5));
    await h.startElsewhere(oldId(5));
    final playing = await h.shows(
      (state) => state.of(rediscover)!.rows[4].track.isPlaying,
    );
    expect(playing.names, names);

    await h.startElsewhere('p2');
    await h.shows((state) => !state.of(rediscover)!.rows[4].track.isPlaying);
    expect(h.state.names, names);
    await h.startElsewhere(oldId(5));
    await h.showsNames({
      rediscover: [...old(1, 4), 'Old 21', ...old(6, 20)],
      moreFromArtists: _ofArtists,
    });
  });

  test('a row stays also when another track starts before the tapped '
      'one', () async {
    final h = await SuggestionsHarness.opened();
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands.tapRow(rediscover, oldId(5));
    await h.startElsewhere('m9');
    await h.showsNames({
      rediscover: old(1, 20),
      moreFromArtists: ['Cedar', 'Dune', 'Birch'],
    });
    await h.startElsewhere(oldId(5));
    await h.shows((state) => state.of(rediscover)!.rows[4].track.isPlaying);
    gate.complete();
    await h.shows((state) => !state.isBusy);
    expect(h.state.names[rediscover], old(1, 20));
  });

  test('a first tap that fails leaves the row of the second one, which is '
      'still starting, in its place', () async {
    final h = await SuggestionsHarness.opened();
    final first = Completer<void>();
    h.actions.startGate = first.future;
    h.commands.tapRow(rediscover, oldId(5));
    final second = Completer<void>();
    h.actions.startGate = second.future;
    h.commands.tapRow(rediscover, oldId(6));
    await waitForEmission<List<QueuedEffect>>(
      subscribe: (onValue) => h.container
          .listen(effectsQueueProvider, (_, queued) => onValue(queued))
          .close,
      matches: (queued) => queued.isNotEmpty,
      trigger: () => first.completeError(StateError('no queue')),
    );

    await h.startElsewhere(oldId(6));
    await h.shows((state) => state.of(rediscover)!.rows[5].track.isPlaying);
    second.complete();
    await h.shows((state) => !state.isBusy);
    await h.startElsewhere(oldId(2));
    await h.shows((state) => state.names[rediscover]![1] != 'Old 02');
    expect(h.state.names[rediscover], ['Old 01', 'Old 21', ...old(3, 20)]);
  });

  test('a tap that starts nothing does not hold the row', () async {
    final h = await SuggestionsHarness.opened();
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands.tapRow(rediscover, oldId(5));
    await h.shows((state) => state.isBusy);
    gate.completeError(StateError('no queue'));
    await h.shows((state) => !state.isBusy);
    await h.startElsewhere(oldId(5));
    await h.shows((state) => state.names[rediscover]![4] == 'Old 21');
  });
}

void _deletedTests() {
  test('tracks that a sync deletes have the next picks in their places, and '
      'the rail goes with the last of them', () async {
    final h = await SuggestionsHarness.opened();
    final states = h.recordStates();
    await h.removeFromLibrary([oldId(2), oldId(9), 'm9', 'm8', 'm7', 'm6']);
    await h.showsNames({
      rediscover: ['Old 01', 'Old 21', ...old(3, 8), 'Old 22', ...old(10, 20)],
    });
    states.forEach(expectWhole);
    expect(h.loads, 1);
  });

  test(
    'when the next picks were deleted too, the ones after them come',
    () async {
      final h = await SuggestionsHarness.opened(oldTracks: 24);
      await h.removeFromLibrary([oldId(2), oldId(21), oldId(22)]);
      await h.showsNames({
        rediscover: ['Old 01', 'Old 23', ...old(3, 20)],
        moreFromArtists: _ofArtists,
      });
      await h.startElsewhere(oldId(3));
      await h.showsNames({
        rediscover: ['Old 01', 'Old 23', 'Old 24', ...old(4, 20)],
        moreFromArtists: _ofArtists,
      });
    },
  );
}

void _manyStepsTest() {
  test('over many starts, taps and new picks no rail is ever empty or has a '
      'track twice, and only a tapped row plays', () async {
    final h = await SuggestionsHarness.opened();
    final states = h.recordStates();
    final random = Random(7);
    for (var step = 0; step < 60; step++) {
      final rails = h.state.rails;
      final shown = rails[random.nextInt(rails.length)];
      final id = shown.rows[random.nextInt(shown.rows.length)].track.id;
      bool isPlaying(SuggestedTrackRow row) => row.track.isPlaying;
      switch (random.nextInt(4)) {
        case 0:
          h.commands.tapRow(shown.rail, id);
          await h.startElsewhere(id);
          await h.shows(
            (state) => state
                .of(shown.rail)!
                .rows
                .any((row) => row.track.id == id && row.track.isPlaying),
          );
          await h.shows((state) => !state.isBusy);
        case 1:
          h.commands
            ..setDownloadedOnly(true)
            ..setDownloadedOnly(false);
          await h.shows(
            (state) => state.rails.every((rail) => rail.status is ReadyStatus),
          );
        default:
          await h.startElsewhere('p2');
          await h.shows(
            (state) => state.rails.every((rail) => !rail.rows.any(isPlaying)),
          );
          await h.startElsewhere(id);
          await h.shows(
            (state) => state.rails.every(
              (rail) => rail.rows.every((row) => row.track.id != id),
            ),
          );
      }
    }
    states.forEach(expectWhole);
  });
}
