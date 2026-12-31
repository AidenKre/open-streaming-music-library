// The rows of a ranking, its count, and what a row does.
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/services/library_actions.dart';

import 'ranking_harness.dart';

void main() {
  _barTests();
  _countTests();
  _emptyTests();
  _rowActionTests();
  _goneTests();
}

const _anchor = Rect.fromLTWH(1, 2, 3, 4);

Listen _november(int day, String track, double minutes) =>
    listen(winter(2026, 11, day), track: track, minutes: minutes);

void _barTests() {
  test('the rows are ranked by listening time, and the bar of a row with more '
      'plays but less time is the shorter one', () async {
    final h = await RankingHarness.create([
      _november(1, 'm1', 30),
      _november(2, 'z1', 5),
      _november(3, 'z1', 5),
      _november(4, 'z1', 5),
    ]);
    final state = await h.openRanking(ItemKind.track);

    expect(state.title, 'Top tracks');
    expect(
      [for (final row in state.rows) (row.rank, row.name, row.plays)],
      [(1, 'Ember', '1 play'), (2, 'Glow', '3 plays')],
    );
    expect([for (final row in state.rows) row.share], [1.0, 0.5]);
  });
}

void _countTests() {
  for (final (kind, title, count) in const [
    (ItemKind.track, 'Top tracks', '3 tracks played in November 2026'),
    (ItemKind.artist, 'Top artists', '3 artists played in November 2026'),
    (ItemKind.album, 'Top albums', '3 albums played in November 2026'),
  ]) {
    test('the count of the ${kind.name} ranking is that of its rows, without '
        'what was deleted', () async {
      final h = await RankingHarness.create([
        _november(1, 'm1', 4),
        _november(2, 'z1', 3),
        _november(3, 'a1', 2),
        _november(4, 'k1', 9),
      ]);
      await h.removeFromLibrary(['k1']);
      final state = await h.openRanking(kind);

      expect((state.title, state.summary), (title, count));
      expect(state.rows, hasLength(3));
    });
  }

  test('one item is counted in the singular, and all time names no '
      'period', () async {
    final h = await RankingHarness.create([_november(1, 'm1', 4)]);
    expect(
      (await h.openRanking(ItemKind.track)).summary,
      '1 track played in November 2026',
    );
    final allTime = await h.openRanking(
      ItemKind.album,
      const LocalAllTimeRange(),
    );
    expect((allTime.summary, allTime.period), ('1 album played', null));
  });
}

void _emptyTests() {
  test('a period without listens says so and has nothing to play', () async {
    final h = await RankingHarness.create([_november(1, 'm1', 4)]);
    final state = await h.openRanking(ItemKind.track, october);

    expect(state.status, const EmptyStatus(message: noListensInPeriodMessage));
    expect((state.rows, state.canPlay), (isEmpty, false));
    h.rankingCommands
      ..pressPlay()
      ..pressShuffle();
    expect(h.actions.calls, isEmpty);
  });

  test('a ranking of all time without listens says that there are '
      'none', () async {
    final h = await RankingHarness.create([]);
    final state = await h.openRanking(
      ItemKind.artist,
      const LocalAllTimeRange(),
    );
    expect(state.status, const EmptyStatus(message: noListensMessage));
  });
}

void _rowActionTests() {
  test('a tap on a track plays it alone, and its long press opens its '
      'menu', () async {
    final h = await RankingHarness.create([_november(1, 'm1', 4)]);
    final id = (await h.openRanking(ItemKind.track)).rows.single.id;
    h.rankingCommands
      ..tapRow(id)
      ..longPressRow(id, _anchor)
      ..tapRow('none');
    await pumpEventQueue();
    h.rankingCommands.pressRowPlay(id);

    expect(h.actions.calls, [
      'playFromList m1 @0 $listeningStatsQueueSource',
      'playFromList m1 @0 $listeningStatsQueueSource',
    ]);
    expect(h.destinations, [
      OpenItemMenu(LibraryItemSubject(await h.track('m1')), _anchor),
    ]);
  });

  for (final (kind, opened, played) in const [
    (
      ItemKind.album,
      OpenAlbum(AlbumScope(artistId: 4, albumId: 24)),
      'play album(4,24)',
    ),
    (ItemKind.artist, OpenArtist(ArtistScope(artistId: 4)), 'play artist(4)'),
  ]) {
    test('a tap on an ${kind.name} opens it, its Play plays it and a right '
        'click opens its menu', () async {
      final h = await RankingHarness.create([_november(1, 'm1', 4)]);
      final id = (await h.openRanking(kind)).rows.single.id;
      h.rankingCommands
        ..tapRow(id)
        ..pressRowPlay(id)
        ..rightClickRow(id, _anchor);

      expect(h.actions.calls, [played]);
      expect(h.destinations.first, opened);
      expect(h.destinations.last, isA<OpenItemMenu>());
    });
  }
}

void _goneTests() {
  test('a row whose track left the library keeps its place and has no tap, '
      'Play or menu', () async {
    final h = await RankingHarness.create([
      _november(1, 'm1', 4),
      _november(2, 'k1', 9),
    ]);
    final before = (await h.openRanking(ItemKind.track)).row('Ember');
    expect((before.isGone, before.canPlay), (false, true));
    await h.removeFromLibrary(['m1']);
    final state = await h.showsRanking((state) => state.row('Ember').isGone);

    final gone = state.row('Ember');
    expect((gone.rank, gone.plays, gone.canPlay), (2, '1 play', false));
    expect(state.row('Haze').canPlay, isTrue);
    h.rankingCommands
      ..tapRow(gone.id)
      ..pressRowPlay(gone.id)
      ..longPressRow(gone.id, _anchor)
      ..rightClickRow(gone.id, _anchor);
    expect(h.actions.calls, isEmpty);
    expect(h.destinations, isEmpty);
  });
}
