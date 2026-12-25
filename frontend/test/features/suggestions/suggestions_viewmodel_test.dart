// When Home's suggestion rails read, and what they show meanwhile, over a small
// library in a database.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/services/settings_service.dart';

import '../../helpers/run_async_until.dart';
import 'suggestions_harness.dart';

const _loadFailed = ErrorStatus(
  message: "Couldn't load suggestions.",
  canRetry: true,
);
const _updateFailed = ErrorStatus(
  message: "Couldn't update suggestions.",
  canRetry: true,
);
const _emptiedByFilter = EmptyStatus(message: 'No downloaded suggestions');
const _ofArtists = SuggestionsHarness.firstOfArtists;

void main() {
  _firstPickTests();
  _settingTests();
  _awayTests();
  _failureTests();
  _newPickTests();
  _filterTests();
  _lateAnswerTests();
  _lifeTests();
}

void _firstPickTests() {
  test('both rails load, then have the tracks to rediscover, 20 at most, and '
      'the unplayed ones of artists heard lately', () async {
    final h = await SuggestionsHarness.create();
    final gate = h.holdLoads();
    h.listen();
    final loading = await h.shows((state) => state.rails.isNotEmpty);
    expect(loading.statuses, const {
      rediscover: LoadingStatus(),
      moreFromArtists: LoadingStatus(),
    });

    gate.complete();
    final state = await h.shows(
      (state) => state.rails.every((rail) => rail.status is ReadyStatus),
    );
    expect(state.names, {rediscover: old(1, 20), moreFromArtists: _ofArtists});
    expect(h.loads, 1);
  });
}

void _settingTests() {
  test('no rail is there and nothing is read until the settings are', () async {
    final settings = Completer<AppSettings>();
    final h = await SuggestionsHarness.create(settings: settings.future);
    expect(h.listen().rails, isEmpty);
    await h.container.pump();
    expect(h.state.rails, isEmpty);
    expect(h.loads, 0);

    settings.complete(const AppSettings());
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});
  });

  test('settings that cannot be read leave both rails in', () async {
    final settings = Completer<AppSettings>();
    final h = await SuggestionsHarness.create(settings: settings.future);
    h.listen();
    settings.completeError(StateError('unreadable'));
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});
  });

  test('a rail that is off is left out, loads alone once it is turned on, and '
      'goes at once when it is turned off', () async {
    final h = await SuggestionsHarness.create(
      settings: const AppSettings().withValue(
        Setting.showMoreFromArtists,
        false,
      ),
    );
    h.listen();
    await h.showsNames({rediscover: old(1, 20)});

    // A new pick of the other rail would show this.
    await h.hear(oldId(1));
    final gate = h.holdLoads();
    h.setShown(moreFromArtists, isShown: true);
    final loading = await h.shows((state) => state.rails.length == 2);
    expect(loading.statuses, const {
      rediscover: ReadyStatus(),
      moreFromArtists: LoadingStatus(),
    });
    gate.complete();
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});

    h.setShown(rediscover, isShown: false);
    await h.showsNames({moreFromArtists: _ofArtists});
    expect(h.loads, 2);
  });
}

void _awayTests() {
  test('while Home is away nothing is read and the rows stay, whatever '
      'happens; coming back reads once for all of it', () async {
    final h = await SuggestionsHarness.opened(onDevice: {oldId(2), oldId(3)});
    final shown = h.state.names;
    h.commands
      ..takeNewPicks()
      ..setHomeVisible(false);
    await h.hear(oldId(3));
    h.commands
      ..takeNewPicks()
      ..setDownloadedOnly(true)
      ..setHomeVisible(false);
    await h.startElsewhere(oldId(4));
    await h.shows((state) => state.rails.first.rows[3].track.isPlaying);
    expect(h.state.names, shown);
    expect(h.loads, 1);

    h.commands
      ..setHomeVisible(true)
      ..setHomeVisible(true);
    await h.showsNames({
      rediscover: ['Old 02'],
      moreFromArtists: [],
    });
    h.commands.setHomeVisible(true);
    await h.container.pump();
    expect(h.loads, 2);
  });

  test('coming back with the same filter keeps the rows until the new ones '
      'are there', () async {
    final h = await SuggestionsHarness.opened();
    await h.hear(oldId(1));
    final states = h.recordStates();
    h.commands
      ..setHomeVisible(false)
      ..setHomeVisible(true);
    await h.showsNames({rediscover: old(2, 21), moreFromArtists: _ofArtists});
    for (final state in states) {
      expect(state.statuses.values, everyElement(const ReadyStatus()));
    }
  });

  test('an answer that comes while Home is away changes nothing', () async {
    final h = await SuggestionsHarness.opened();
    await h.hear(oldId(1));
    final gate = h.holdLoads();
    h.commands.takeNewPicks();
    await turnsUntil(() => h.loads == 2, reason: 'the read');
    h.commands.setHomeVisible(false);
    final states = h.recordStates();
    gate.complete();
    await turnsUntil(() => h.snapshots.taken.length == 2, reason: 'the answer');
    await h.hear(oldId(2));
    h.commands.setHomeVisible(true);
    await h.showsNames({rediscover: old(3, 22), moreFromArtists: _ofArtists});
    expect(
      [for (final state in states) state.names[rediscover]!.first],
      ['Old 03'],
    );
  });
}

void _failureTests() {
  test('a failed first read is told in both rails, and Try again reads them '
      'once more', () async {
    final h = await SuggestionsHarness.create();
    h
      ..areLoadsFailing = true
      ..listen();
    await h.shows(
      (state) =>
          state.rails.length == 2 &&
          state.rails.every((rail) => rail.status == _loadFailed),
    );

    h.areLoadsFailing = false;
    final gate = h.holdLoads();
    h.commands.retry();
    await h.shows(
      (state) => state.rails.every((rail) => rail.status is LoadingStatus),
    );
    gate.complete();
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});
    expect(h.loads, 2);
  });

  test('new picks that cannot be read leave the rows and say so, and Try again '
      'does nothing more once they are read', () async {
    final h = await SuggestionsHarness.opened();
    await h.hear(oldId(1));
    h
      ..areLoadsFailing = true
      ..commands.takeNewPicks();
    final failed = await h.shows(
      (state) =>
          state.rails.every((rail) => rail.updateStatus == _updateFailed),
    );
    expect(failed.names, {rediscover: old(1, 20), moreFromArtists: _ofArtists});
    expect(failed.statuses.values, everyElement(const ReadyStatus()));

    h
      ..areLoadsFailing = false
      ..commands.retry();
    final state = await h.showsNames({
      rediscover: old(2, 21),
      moreFromArtists: _ofArtists,
    });
    expect(state.rails.first.updateStatus, const ReadyStatus());
    h.commands.retry();
    await h.container.pump();
    h.commands.setDownloadedOnly(true);
    await h.shows(
      (state) => state.rails.every((rail) => rail.status == _emptiedByFilter),
    );
    expect(h.loads, 4);
  });

  test('Try again reads only the rail that could not be read', () async {
    final h = await SuggestionsHarness.create(
      settings: const AppSettings().withValue(Setting.showRediscover, false),
    );
    h.listen();
    await h.showsNames({moreFromArtists: _ofArtists});
    h
      ..areLoadsFailing = true
      ..setShown(rediscover, isShown: true);
    await h.shows((state) => state.of(rediscover)?.status == _loadFailed);

    await h.hear('m9');
    h
      ..areLoadsFailing = false
      ..commands.retry();
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});
  });
}

void _newPickTests() {
  test('new picks leave out the current track, also one that starts while they '
      'are read', () async {
    final h = await SuggestionsHarness.create();
    await h.startElsewhere(oldId(2));
    h.listen();
    await h.showsNames({
      rediscover: ['Old 01', ...old(3, 21)],
      moreFromArtists: _ofArtists,
    });

    await h.startElsewhere('p2');
    await h.hear(oldId(1));
    final states = h.recordStates();
    final gate = Completer<void>();
    h.reads.tracksByUuidGate = gate.future;
    final reads = h.reads.tracksByUuidReads.length;
    h.commands.takeNewPicks();
    await turnsUntil(
      () => h.reads.tracksByUuidReads.length > reads,
      reason: 'the tracks of the new picks',
    );
    await h.startElsewhere(oldId(2));
    gate.complete();
    await h.showsNames({rediscover: old(3, 22), moreFromArtists: _ofArtists});
    expect(
      states.where((state) => state.names[rediscover]!.contains('Old 02')),
      isEmpty,
    );
  });

  test('new plays and downloads change no pick, but the rows follow their '
      'tracks', () async {
    final h = await SuggestionsHarness.opened();
    await h.hear(oldId(1));
    await h.finishDownload(oldId(2));
    await h.rename(oldId(3), 'New name');
    final state = await h.shows(
      (state) => state.names[rediscover]![2] == 'New name',
    );
    expect(state.names[rediscover], [...old(1, 2), 'New name', ...old(4, 20)]);
    expect(
      state.of(rediscover)!.rows[1].track.download,
      const DownloadSaved(quality: null),
    );
    expect(h.loads, 1);
  });

  test('asking twice at once reads once', () async {
    final h = await SuggestionsHarness.opened();
    await h.hear(oldId(1));
    h.commands
      ..takeNewPicks()
      ..takeNewPicks();
    await h.showsNames({rediscover: old(2, 21), moreFromArtists: _ofArtists});
    expect(h.loads, 2);
  });

  test('asking twice during a read reads once more, whose answer alone is '
      'shown', () async {
    final h = await SuggestionsHarness.opened();
    final states = h.recordStates();
    final first = h.holdLoads();
    h.commands.takeNewPicks();
    await turnsUntil(() => h.loads == 2, reason: 'the read');
    await h.hear(oldId(1));

    final second = h.holdLoads();
    h.commands
      ..takeNewPicks()
      ..takeNewPicks();
    first.complete();
    await turnsUntil(() => h.loads == 3, reason: 'the read after it');
    await h.hear(oldId(2));
    second.complete();
    await h.showsNames({rediscover: old(3, 22), moreFromArtists: _ofArtists});
    expect(
      {for (final state in states) state.names[rediscover]!.first},
      {'Old 03'},
    );
    expect(h.loads, 3);
  });
}

void _filterTests() {
  test('with the filter of Home the rails load again with only what is '
      'downloaded, and the same value reads nothing', () async {
    final h = await SuggestionsHarness.opened(
      onDevice: {oldId(3), oldId(22), 'm7'},
    );
    h.commands.setDownloadedOnly(false);
    await h.container.pump();
    expect(h.loads, 1);
    final gate = h.holdLoads();
    h.commands.setDownloadedOnly(true);
    final loading = await h.shows(
      (state) => state.rails.every((rail) => rail.status is LoadingStatus),
    );
    expect(loading.names, {
      rediscover: <String>[],
      moreFromArtists: <String>[],
    });
    gate.complete();
    await h.showsNames({
      rediscover: ['Old 03', 'Old 22'],
      moreFromArtists: ['Cedar'],
    });
    expect(h.loads, 2);

    h.commands.setDownloadedOnly(false);
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});
  });

  test('a rail emptied by the filter says so, and one with nothing to suggest '
      'is left out, with the filter too', () async {
    final h = await SuggestionsHarness.create(oldTracks: 0);
    h.listen();
    await h.showsNames({moreFromArtists: _ofArtists});
    h.commands.setDownloadedOnly(true);
    final state = await h.shows(
      (state) => state.of(moreFromArtists)?.status == _emptiedByFilter,
    );
    expect(state.names, {moreFromArtists: <String>[]});
  });

  test('going offline does not change the filter', () async {
    final h = await SuggestionsHarness.opened();
    final names = h.state.names;
    h.goOffline();
    final state = await h.shows(
      (state) => !state.rails.first.rows.first.track.canPlay,
    );
    expect(state.names, names);
    expect(h.loads, 1);
  });
}

void _lateAnswerTests() {
  test('an answer for an earlier filter is never shown', () async {
    final h = await SuggestionsHarness.opened(onDevice: {oldId(5)});
    final gate = h.holdLoads();
    h.commands.setDownloadedOnly(true);
    await turnsUntil(() => h.loads == 2, reason: 'the first read');
    final states = h.recordStates();
    h.commands.setDownloadedOnly(false);
    gate.complete();
    await h.showsNames({rediscover: old(1, 20), moreFromArtists: _ofArtists});
    for (final state in states) {
      expect(state.names[rediscover], isNot(['Old 05']));
      expect(state.statuses.values, isNot(contains(_emptiedByFilter)));
    }
  });

  test('a failure of an earlier read is never told', () async {
    final h = await SuggestionsHarness.opened();
    h.areLoadsFailing = true;
    final gate = h.holdLoads();
    h.commands.takeNewPicks();
    await turnsUntil(() => h.loads == 2, reason: 'the first read');
    final states = h.recordStates();
    h.snapshots.captureGate = null;
    await h.hear(oldId(1));
    h.commands.takeNewPicks();
    h.snapshots.isFailing = (_) => h.loads < 3;
    gate.complete();
    await h.showsNames({rediscover: old(2, 21), moreFromArtists: _ofArtists});
    for (final state in states) {
      expect(state.rails.first.updateStatus, const ReadyStatus());
    }
  });

  test('a rail turned off during a read stays out, and the other takes the '
      'answer', () async {
    final h = await SuggestionsHarness.opened();
    await h.hear('m9');
    final gate = h.holdLoads();
    h.commands.takeNewPicks();
    await turnsUntil(() => h.loads == 2, reason: 'the read');
    h.setShown(rediscover, isShown: false);
    await h.shows((state) => state.of(rediscover) == null);
    gate.complete();
    final state = await h.showsNames({
      moreFromArtists: ['Birch', 'Dune', 'Cedar'],
    });
    expect(state.rails.single.updateStatus, const ReadyStatus());
  });

  test('a rail turned off while new picks wait for the end of a read leaves '
      'them to the other', () async {
    final h = await SuggestionsHarness.opened();
    final gate = h.holdLoads();
    h.commands.takeNewPicks();
    await turnsUntil(() => h.loads == 2, reason: 'the first read');
    h.commands.takeNewPicks();
    h.setShown(rediscover, isShown: false);
    await h.shows((state) => state.of(rediscover) == null);
    await h.hear('m9');
    gate.complete();
    await h.showsNames({
      moreFromArtists: ['Birch', 'Dune', 'Cedar'],
    });
    expect(h.loads, 3);
  });

  test('a rail turned off and on again during a read takes the later '
      'answer', () async {
    final h = await SuggestionsHarness.opened();
    final gate = h.holdLoads();
    h.commands.takeNewPicks();
    await turnsUntil(() => h.loads == 2, reason: 'the first read');
    h.setShown(rediscover, isShown: false);
    await h.shows((state) => state.of(rediscover) == null);
    h.setShown(rediscover, isShown: true);
    await h.shows((state) => state.of(rediscover) != null);
    await h.hear(oldId(1));
    gate.complete();
    await h.showsNames({rediscover: old(2, 21), moreFromArtists: _ofArtists});
    expect(h.loads, 3);
  });
}

void _lifeTests() {
  test('the rows stay while the rails are not drawn, without a watch on the '
      'library, and follow it again after', () async {
    final h = await SuggestionsHarness.opened();
    final names = h.state.names;
    expect(h.reads.openUuidWatches, 1);
    h.leave();
    await turnsUntil(
      () => h.reads.openUuidWatches == 0,
      reason: 'the end of the watch',
    );
    await h.rename(oldId(1), 'New name');
    expect(h.listen().names, names);
    await h.shows((state) => state.names[rediscover]!.first == 'New name');
    expect(h.loads, 1);
  });

  test('the end of the session ends the watch and drops a read that is '
      'out', () async {
    final h = await SuggestionsHarness.opened();
    final gate = h.holdLoads();
    h.commands
      ..takeNewPicks()
      ..retry();
    await turnsUntil(() => h.loads == 2, reason: 'the read');
    h.commands.takeNewPicks();
    h.container.dispose();
    gate.complete();
    await turnsUntil(
      () => h.reads.openUuidWatches == 0 && h.snapshots.taken.length == 2,
      reason: 'the end of the watch and the read',
    );
    await pumpEventQueue();
    expect(h.loads, 2);
  });
}
