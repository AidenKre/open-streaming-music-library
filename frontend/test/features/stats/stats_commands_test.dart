import 'dart:async';

// The refresh, what takes the numbers again, and the rows.
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/run_async_until.dart';
import 'stats_harness.dart';

void main() {
  _refreshTests();
  _failedRefreshTests();
  _returnTests();
  _lateAnswerTests();
  _retakeTests();
  _rowTests();
  _tapWhileStartingTests();
  _goneRowTests();
  _offlineTests();
  _seeAllTests();
  _settingsTests();
}

const _anchor = Rect.fromLTWH(1, 2, 3, 4);

Listen _december(int day, {String track = 'm1', double minutes = 10}) =>
    listen(winter(2026, 12, day), track: track, minutes: minutes);

void _refreshTests() {
  test('Refresh syncs the library and the history once, then takes the numbers '
      'of the period that is on screen by then', () async {
    final h = await StatsHarness.create([
      listen(winter(2026, 11, 5), minutes: 7),
      _december(1),
    ]);
    await h.open();
    unawaited(h.commands.pressRefresh());
    unawaited(h.commands.pressRefresh());
    expect(h.sync.userSyncs, hasLength(1));
    await turnsUntil(() => h.historyPasses.isNotEmpty, reason: 'a pass');
    h.commands.pressPrevious();
    await h.showsNumbers();
    await h.hear(listen(winter(2026, 11, 6), minutes: 8));

    h.sync.userSyncs.single.complete(const NoSyncLine());
    await h.container.pump();
    expect(h.stats.asked, hasLength(2));
    h.historyPasses.single.complete(const PassDone());
    final state = await h.shows((state) => state.listeningTime == '0 h 15 m');
    expect(state.title, 'November 2026');
    expect(h.stats.asked, hasLength(3));

    unawaited(h.commands.pressRefresh());
    expect(h.sync.userSyncs, hasLength(2));
  });

  test(
    'Refresh is busy until the library and the history have synced',
    () async {
      final h = await StatsHarness.create([_december(1)]);
      await h.open();
      var ended = false;
      unawaited(h.commands.pressRefresh().then((_) => ended = true));
      h.sync.userSyncs.single.complete(const NoSyncLine());
      await turnsUntil(() => h.historyPasses.isNotEmpty, reason: 'a pass');
      await pumpEventQueue();
      expect(ended, isFalse);

      h.historyPasses.single.complete(const PassDone());
      await pumpEventQueue();
      expect(ended, isTrue);
    },
  );

  test('Refresh syncs the history at once, also while a sync that failed waits '
      'for its next try', () async {
    final h = await StatsHarness.create([_december(1)]);
    await h.open();
    unawaited(h.commands.pressRefresh());
    h.sync.userSyncs.single.complete(const NoSyncLine());
    await turnsUntil(() => h.historyPasses.isNotEmpty, reason: 'a pass');
    h.historyPasses.single.complete(const PassFailed(BackoffReason.transient));
    await turnsUntil(() => h.stats.asked.length == 2, reason: 'a snapshot');
    expect(h.historyTimers.active, hasLength(1));

    unawaited(h.commands.pressRefresh());
    await turnsUntil(() => h.historyPasses.length == 2, reason: 'a pass');
    expect(h.historyTimers.active, isEmpty);
  });
}

void _failedRefreshTests() {
  for (final (name, line, end) in <(String, SyncLine, SyncLine?)>[
    ('failed', const SyncFailedLine(), const SyncFailedLine()),
    ('was refused', const SyncRefusedLine('No.'), const SyncRefusedLine('No.')),
    ('never began', const NoSyncLine(), null),
  ]) {
    test('a sync that $name leaves the numbers as they were, below its '
        'line', () async {
      final h = await StatsHarness.create([_december(1)]);
      final before = await h.open();
      await h.hear(_december(2));
      h.states.clear();
      unawaited(h.commands.pressRefresh());
      h.sync.set(const TrackSyncState(library: SyncingLine()));
      expect(h.state.syncLine, const SyncingLine());
      h.sync.set(TrackSyncState(library: line));
      h.sync.userSyncs.single.complete(end);
      await turnsUntil(() => h.historyPasses.isNotEmpty, reason: 'a pass');
      h.historyPasses.single.complete(const PassDone());
      await pumpEventQueue();

      expect(h.state.syncLine, line);
      expect(h.stats.asked, hasLength(1));
      expect(h.state.status, const ReadyStatus());
      expect({for (final state in h.states) state.numbers}, {before.numbers});
      unawaited(h.commands.pressRefresh());
      expect(h.sync.userSyncs, hasLength(2));
    });
  }
}

void _returnTests() {
  test('opening the page and each return to it take the numbers again and '
      'start no sync', () async {
    final h = await StatsHarness.create([_december(1)]);
    expect((await h.open()).listeningTime, '0 h 10 m');
    final navigation = h.container.read(navigationCommandsProvider)
      ..open(const OpenRanking(ItemKind.track, LocalAllTimeRange()));
    h.stopDrawing();
    await h.hear(_december(2, minutes: 5));
    await h.container.pump();
    expect(h.stats.asked, hasLength(1));

    closeTopPage(h.container);
    h.draw();
    // The last numbers stay on screen meanwhile.
    expect(h.state.listeningTime, '0 h 10 m');
    await h.shows((state) => state.listeningTime == '0 h 15 m');
    expect(h.stats.asked, hasLength(2));

    navigation.open(const OpenStats(), tab: ShellTab.search);
    await h.container.pump();
    expect(h.state.status, const ReadyStatus());
    expect(h.stats.asked, hasLength(3));
    navigation.selectTab(ShellTab.home);
    await h.container.pump();
    expect(h.stats.asked, hasLength(4));
    expect(h.sync.userSyncs, isEmpty);
    expect(h.sync.syncs + h.sync.freshSyncs, 0);
    expect(h.historyPasses, isEmpty);
  });
}

void _lateAnswerTests() {
  test('numbers that arrive while another page is shown do not keep the '
      'return from taking them again', () async {
    final h = await StatsHarness.create([_december(1)]);
    h.stats.holdsUp = true;
    h.press();
    await turnsUntil(() => h.stats.gates.length == 1, reason: 'a snapshot');
    h.container
        .read(navigationCommandsProvider)
        .open(const OpenRanking(ItemKind.track, LocalAllTimeRange()));
    h.stopDrawing();
    h.stats.gates.single.complete();
    await h.answered(0);
    await h.hear(_december(2, minutes: 5));
    h.stats.holdsUp = false;
    closeTopPage(h.container);
    h.draw();
    await h.shows((state) => state.listeningTime == '0 h 15 m');
    expect(h.stats.asked, hasLength(2));
  });
}

void _retakeTests() {
  test('numbers that could not be taken again stay on screen', () async {
    final h = await StatsHarness.create([_december(1)]);
    final before = await h.open();
    h.stats.fails = true;
    unawaited(h.commands.pressRefresh());
    h.sync.userSyncs.single.complete(const NoSyncLine());
    await turnsUntil(() => h.historyPasses.isNotEmpty, reason: 'a pass');
    h.historyPasses.single.complete(const PassDone());
    await turnsUntil(() => h.stats.asked.length == 2, reason: 'a snapshot');
    await h.answered(1);
    expect(h.state.status, const ReadyStatus());
    expect(h.state.numbers, before.numbers);
  });
}

void _rowTests() {
  test('a tap plays the one track, and opens an album or an artist; a long '
      'press and a right click open the item menu', () async {
    final h = await StatsHarness.create([
      _december(1),
      _december(2, track: 'k1', minutes: 20),
    ]);
    final state = await h.open();
    String id(ItemKind kind, String name) => state.row(kind, name).id;
    h.commands
      ..tapRow(ItemKind.track, id(ItemKind.track, 'Ember'))
      ..tapRow(ItemKind.album, id(ItemKind.album, 'Moth'))
      ..tapRow(ItemKind.artist, id(ItemKind.artist, 'Ann'))
      ..longPressRow(ItemKind.track, id(ItemKind.track, 'Ember'), _anchor)
      ..rightClickRow(ItemKind.artist, id(ItemKind.artist, 'Di'), _anchor)
      ..tapRow(ItemKind.album, 'none');

    expect(h.actions.calls, ['playFromList m1 @0 listening_stats']);
    const ann = ArtistScope(artistId: 4);
    final ember = await h.track('m1');
    expect(h.destinations, [
      const OpenAlbum(AlbumScope(artistId: 4, albumId: 24)),
      const OpenArtist(ann),
      OpenItemMenu(LibraryItemSubject(ember), _anchor),
      const OpenItemMenu(LibraryItemSubject(ArtistScope(artistId: 1)), _anchor),
    ]);
  });
}

void _tapWhileStartingTests() {
  test('a second track is tapped while the first is being started', () async {
    final h = await StatsHarness.create([
      _december(1),
      _december(2, track: 'k1', minutes: 20),
    ]);
    final state = await h.open();
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands
      ..tapRow(ItemKind.track, state.row(ItemKind.track, 'Ember').id)
      ..tapRow(ItemKind.track, state.row(ItemKind.track, 'Haze').id);
    expect(h.actions.calls, [
      'playFromList m1 @0 listening_stats',
      'playFromList k1 @0 listening_stats',
    ]);
    gate.complete();
  });
}

void _goneRowTests() {
  test('a row whose item left the library keeps its name and its numbers, and '
      'has no tap and no menu', () async {
    final h = await StatsHarness.create([
      _december(1),
      _december(2, track: 'k1', minutes: 20),
    ]);
    final before = (await h.open()).row(ItemKind.track, 'Ember');
    expect((before.isGone, before.canTap), (false, true));
    await h.removeFromLibrary(['m1']);
    final state = await h.shows(
      (state) => state.row(ItemKind.track, 'Ember').isGone,
    );

    final gone = state.row(ItemKind.track, 'Ember');
    expect((gone.rank, gone.plays, gone.canTap), (2, '1 play', false));
    expect(state.row(ItemKind.track, 'Haze').isGone, isFalse);
    expect(state.listeningTime, '0 h 30 m');
    h.commands
      ..tapRow(ItemKind.track, gone.id)
      ..longPressRow(ItemKind.track, gone.id, _anchor)
      ..rightClickRow(ItemKind.track, gone.id, _anchor);
    expect(h.actions.calls, isEmpty);
    expect(h.destinations, isEmpty);
  });
}

void _offlineTests() {
  test('offline there is no refresh, and only a track on this device can be '
      'tapped, while albums and artists open', () async {
    final h = await StatsHarness.create([
      _december(1),
      _december(2, track: 'z1'),
    ], offline: true);
    final state = await h.open();
    expect(state.canRefresh, isFalse);
    bool canTap(ItemKind kind, String name) => state.row(kind, name).canTap;
    expect(canTap(ItemKind.track, 'Ember'), isFalse);
    expect(canTap(ItemKind.track, 'Glow'), isTrue);
    expect(canTap(ItemKind.artist, 'Ann'), isTrue);

    unawaited(h.commands.pressRefresh());
    h.commands
      ..tapRow(ItemKind.track, 'm1')
      ..tapRow(ItemKind.track, 'z1');
    expect(h.sync.userSyncs, isEmpty);
    expect(h.actions.calls, ['playFromList z1 @0 listening_stats']);
    h.goOnline();
    expect(h.state.canRefresh, isTrue);
  });
}

void _seeAllTests() {
  test('See all opens the ranking of the frame and period on screen', () async {
    final h = await StatsHarness.create([listen(winter(2026, 11, 5))]);
    await h.open();
    h.commands.pressPrevious();
    await h.showsNumbers();
    h.commands
      ..pressSeeAll(ItemKind.album)
      ..setFrame(StatsFrame.allTime);
    await h.showsNumbers();
    h.commands.pressSeeAll(ItemKind.artist);

    expect(h.destinations, [
      OpenRanking(ItemKind.album, LocalMonthRange(2026, 11)),
      const OpenRanking(ItemKind.artist, LocalAllTimeRange()),
    ]);
  });
}

void _settingsTests() {
  test('the settings open for the line of a restored server', () async {
    final h = await StatsHarness.create([_december(1)]);
    await h.open();
    h.commands.pressSettings();
    expect(h.destinations, [const OpenSettings()]);
  });
}
