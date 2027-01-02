// What takes a ranking again, and Play and Shuffle over it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/run_async_until.dart';
import 'ranking_harness.dart';

void main() {
  _refreshTests();
  _returnTests();
  _playTests();
  _offPlayTests();
}

/// Glow is heard longest and Ember least: the order of the ids the other way
/// round.
List<Listen> _ranked() => [
  listen(winter(2026, 11, 1), track: 'a1', minutes: 2),
  listen(winter(2026, 11, 2), track: 'm1', minutes: 3),
  listen(winter(2026, 11, 3), track: 'z1', minutes: 4),
];

void _refreshTests() {
  test('Refresh syncs once and then takes a new snapshot', () async {
    final h = await RankingHarness.create(_ranked());
    await h.openRanking(ItemKind.track);
    await h.hear(listen(winter(2026, 11, 4), track: 'k1', minutes: 9));
    unawaited(h.rankingCommands.pressRefresh());
    unawaited(h.rankingCommands.pressRefresh());
    expect(h.sync.userSyncs, hasLength(1));
    h.sync.userSyncs.single.complete(const NoSyncLine());
    await turnsUntil(() => h.historyPasses.isNotEmpty, reason: 'a pass');
    expect(h.rankings.firsts, hasLength(1));
    h.historyPasses.single.complete(const PassDone());

    final state = await h.showsRanking((state) => state.rows.length == 4);
    expect(state.names.first, 'Haze');
    expect(state.summary, '4 tracks played in November 2026');
  });

  for (final (name, line, end) in <(String, SyncLine, SyncLine?)>[
    ('failed', const SyncFailedLine(), const SyncFailedLine()),
    ('was refused', const SyncRefusedLine('No.'), const SyncRefusedLine('No.')),
    ('never began', const NoSyncLine(), null),
  ]) {
    test('a sync that $name leaves the ranking as it was, below its '
        'line', () async {
      final h = await RankingHarness.create(_ranked());
      final before = await h.openRanking(ItemKind.track);
      unawaited(h.rankingCommands.pressRefresh());
      h.sync.set(TrackSyncState(library: line));
      h.sync.userSyncs.single.complete(end);
      await turnsUntil(() => h.historyPasses.isNotEmpty, reason: 'a pass');
      h.historyPasses.single.complete(const PassDone());
      await pumpEventQueue();

      expect(h.ranking.syncLine, line);
      expect(h.ranking.rows, before.rows);
      expect(h.rankings.firsts, hasLength(1));
    });
  }
}

void _returnTests() {
  test(
    'a return to the page takes a new snapshot and starts no sync',
    () async {
      final h = await RankingHarness.create(_ranked());
      await h.openRanking(ItemKind.track);
      h.container.read(navigationCommandsProvider).open(const OpenStats());
      h.stopDrawingRanking();
      await h.hear(listen(winter(2026, 11, 4), track: 'k1', minutes: 9));
      closeTopPage(h.container);
      h.drawRanking();
      await h.showsRanking((state) => state.rows.length == 4);

      expect(h.rankings.firsts, hasLength(2));
      expect(h.sync.userSyncs, isEmpty);
      expect(h.sync.syncs + h.sync.freshSyncs, 0);
      expect(h.historyPasses, isEmpty);
    },
  );
}

void _playTests() {
  for (final (kind, shuffled) in const [
    (ItemKind.track, false),
    (ItemKind.artist, true),
    (ItemKind.album, false),
  ]) {
    test('${shuffled ? 'Shuffle' : 'Play'} takes the whole ${kind.name} '
        'ranking in rank order', () async {
      final h = await RankingHarness.create(_ranked());
      await h.openPlayable(kind);
      shuffled
          ? h.rankingCommands.pressShuffle()
          : h.rankingCommands.pressPlay();

      expect(h.actions.calls, [shuffled ? 'shuffleList' : 'playList']);
      final list = h.actions.lists.single as RankingList;
      expect(list.kind, kind);
      expect(await h.startedTracks(), ['z1', 'm1', 'a1']);
    });
  }

  test('a Play refused because the history changed takes a new '
      'snapshot', () async {
    final h = await RankingHarness.create(_ranked());
    await h.openPlayable(ItemKind.track);
    h.actions.scopeOutcome = const RejectedExpiredSnapshot();
    h.rankingCommands.pressPlay();
    await turnsUntil(() => h.rankings.firsts.length == 2, reason: 'a read');
  });

  test('a second press while the list starts does nothing', () async {
    final h = await RankingHarness.create(_ranked());
    await h.openPlayable(ItemKind.track);
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.rankingCommands
      ..pressPlay()
      ..pressShuffle()
      ..pressRowPlay(h.ranking.rows.first.id);
    expect(h.ranking.isBusy, isTrue);
    expect(h.actions.calls, ['playList']);

    gate.complete();
    await h.showsRanking((state) => !state.isBusy);
  });
}

void _offPlayTests() {
  test('offline there is no refresh, and Play is off where nothing of the '
      'ranking is on the device', () async {
    final h = await RankingHarness.create([
      listen(winter(2026, 11, 2), track: 'm1'),
    ], offline: true);
    await h.openRanking(ItemKind.track);
    final state = await h.showsRanking((state) => state.playOffReason != null);

    expect((state.canPlay, state.canRefresh), (false, false));
    expect(state.playOffReason, 'Nothing here plays offline.');
    expect(state.rows.single.canPlay, isFalse);
    h.rankingCommands
      ..pressPlay()
      ..pressShuffle()
      ..pressRowPlay(state.rows.single.id);
    unawaited(h.rankingCommands.pressRefresh());
    expect(h.actions.calls, isEmpty);
    expect(h.sync.userSyncs, isEmpty);

    h.goOnline();
    await h.showsRanking((state) => state.canPlay && state.canRefresh);
  });
}
