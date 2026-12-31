// The pages of a ranking, and the period that it is of.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/stats_period.dart';

import '../../helpers/run_async_until.dart';
import 'ranking_harness.dart';

void main() {
  _pagingTests();
  _failureTests();
  _periodTests();
}

/// One listen of each of [count] tracks, the first the longest.
List<Listen> _many(int count) => [
  for (var index = 0; index < count; index++)
    listen(
      winter(2026, 11, 1, 0, index),
      track: extraTrack(index),
      minutes: 100.0 - index,
    ),
];

void _pagingTests() {
  test('loadMore reads the rows after the first 50 of the same snapshot, once '
      'while they are on the way', () async {
    final h = await RankingHarness.create(_many(52), extra: 52);
    final first = await h.openRanking(ItemKind.track);
    expect((first.rows.length, first.moreStatus), (50, const LoadingStatus()));
    expect(first.summary, '52 tracks played in November 2026');
    await h.hear(listen(winter(2026, 11, 2), track: 'm1', minutes: 500));

    h.rankings.holdsUp = true;
    h.rankingCommands
      ..loadMore()
      ..loadMore();
    await turnsUntil(() => h.rankings.gates.length == 1, reason: 'a page');
    h.rankingCommands.loadMore();
    h.rankings.gates.single.complete();
    final all = await h.showsRanking((state) => state.rows.length == 52);

    expect(all.moreStatus, const ReadyStatus());
    expect(all.rows.last.rank, 52);
    expect(all.names.first, 'Song t00');
    expect((h.rankings.pages, h.rankings.firsts.length), (1, 1));
  });

  test('a later page of a history that has changed since takes a new '
      'snapshot', () async {
    final h = await RankingHarness.create(_many(51), extra: 51);
    await h.openRanking(ItemKind.track);
    await h.removeFromLibrary([extraTrack(50)]);
    h.rankingCommands.loadMore();
    final renewed = await h.showsRanking(
      (state) => state.summary == '50 tracks played in November 2026',
    );

    expect(h.rankings.firsts, hasLength(2));
    expect(renewed.moreStatus, const ReadyStatus());
  });
}

void _failureTests() {
  test('a later page that fails keeps the rows and is read again by Try '
      'again only', () async {
    final h = await RankingHarness.create(_many(51), extra: 51);
    await h.openRanking(ItemKind.track);
    h.rankings.fails = true;
    h.rankingCommands.loadMore();
    final failed = await h.showsRanking(
      (state) => state.moreStatus is ErrorStatus,
    );

    expect(
      failed.moreStatus,
      const ErrorStatus(message: rankingRowsFailedMessage, canRetry: true),
    );
    expect((failed.status, failed.rows.length), (const ReadyStatus(), 50));
    h.rankings.fails = false;
    h.rankingCommands.loadMore();
    expect(h.rankings.pages, 1);
    h.rankingCommands.retry();
    await h.showsRanking((state) => state.rows.length == 51);
    expect(h.rankings.pages, 2);
  });

  test('a ranking that cannot be read says so and is read again by Try '
      'again', () async {
    final h = await RankingHarness.create([listen(winter(2026, 11, 5))]);
    h.rankings.fails = true;
    h.pressRanking(ItemKind.track);
    final failed = await h.showsRanking((state) => state.status is ErrorStatus);
    expect(
      failed.status,
      const ErrorStatus(message: statsLoadFailedMessage, canRetry: true),
    );
    expect(
      (failed.canPlay, failed.summary),
      (false, 'Tracks played in November 2026'),
    );

    h.rankings.fails = false;
    h.rankingCommands.retry();
    await h.showsRanking((state) => state.status is ReadyStatus);
  });
}

void _periodTests() {
  List<Listen> twoMonths() => [
    listen(winter(2026, 10, 5), track: 'a1'),
    listen(winter(2026, 11, 5), track: 'm1', minutes: 20),
    listen(winter(2026, 11, 6), track: 'z1'),
  ];

  test('the page starts on the period it was opened with, and another period '
      'or frame reads the ranking and its count again', () async {
    final h = await RankingHarness.create(twoMonths());
    final opened = await h.openRanking(ItemKind.track, october);
    expect(
      (opened.frame, opened.period?.title),
      (StatsFrame.month, 'October 2026'),
    );
    expect(opened.names, ['Fog']);

    h.rankings.holdsUp = true;
    h.rankingCommands.pressNext();
    await turnsUntil(() => h.rankings.gates.length == 1, reason: 'a read');
    final reading = h.ranking;
    expect((reading.status, reading.rows.length), (const LoadingStatus(), 0));
    expect(reading.summary, 'Tracks played in November 2026');
    h.rankings.holdsUp = false;
    h.rankings.gates.single.complete();
    final next = await h.showsRanking((state) => state.rows.length == 2);
    expect(next.summary, '2 tracks played in November 2026');
    expect(next.period?.title, 'November 2026');

    h.rankingCommands.setFrame(StatsFrame.year);
    final year = await h.showsRanking((state) => state.rows.length == 3);
    expect(year.summary, '3 tracks played in 2026');
    expect(h.rankings.firsts.length, 3);
  });

  test('the rows of a period that was left while they were read are never '
      'shown', () async {
    final h = await RankingHarness.create(twoMonths());
    h.rankings.holdsUp = true;
    h.pressRanking(ItemKind.track);
    await turnsUntil(() => h.rankings.gates.length == 1, reason: 'a read');
    h.rankingCommands.pressPrevious();
    await turnsUntil(() => h.rankings.gates.length == 2, reason: 'a read');
    h.rankings.gates[1].complete();
    await h.showsRanking((state) => state.status is ReadyStatus);
    h.rankings.gates[0].complete();
    await pumpEventQueue();

    expect(h.ranking.names, ['Fog']);
    expect(h.ranking.summary, '1 track played in October 2026');
  });
}
