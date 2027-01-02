import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/search/search_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/library_row.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'search_harness.dart';

final _swarm = seeAll(MediaKind.tracks, text: 'swarm');

/// Swarm [first] to [last], each [step] apart.
List<String> _swarmed(int first, int last, {int step = 1}) => [
  for (var n = first; n <= last; n += step) 'Swarm ${'$n'.padLeft(3, '0')}',
];

OpenSeeAll _destination(SearchSeeAllPage page) =>
    OpenSeeAll(page.search, downloadedOnly: page.downloadedOnly);

void main() {
  _pageTests();
  _playTests();
  _offTests();
  _filterTests();
  _refreshTests();
  _keepTests();
}

void _pageTests() {
  test(
    'the page grows past what Search shows; another filter gives its first '
    'rows again, and a changed row does not',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(hasMany: true);
      final first = await h.open(_swarm);
      expect(first.names, _swarmed(1, 50));
      expect((first.count, first.moreStatus), (120, const LoadingStatus()));
      expect(first.rows.first.nameMatches, [(start: 0, end: 5)]);
      h.on(_swarm).loadMore();
      await h.pageShows(_swarm, (state) => state.rows.length == 100);

      await h.retitle('many-2', 'Swallow');
      final changed = await h.pageShows(
        _swarm,
        (state) => state.names.contains('Swallow'),
      );
      expect(changed.rows, hasLength(100));

      h.on(_swarm).pressDownloaded();
      final filtered = await h.pageShows(
        _swarm,
        (state) => state.isDownloadedOnly && state.isRead,
      );
      expect(filtered.names, _swarmed(1, 99, step: 2));
      expect(filtered.count, 60);
    }),
  );

  test(
    'a failed read of more rows keeps those there are until a retry',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(hasMany: true);
      await h.open(_swarm);
      h.reads.areListsFailing = true;
      h.on(_swarm).loadMore();
      const failure = ErrorStatus(
        message: "Couldn't load more of your library.",
        canRetry: true,
      );
      final failed = await h.pageShows(
        _swarm,
        (state) => state.moreStatus == failure,
      );
      expect(failed.names, _swarmed(1, 50));
      expect(failed.status, const ReadyStatus());
      h.reads.areListsFailing = false;
      h.on(_swarm).retry();
      await h.pageShows(_swarm, (state) => state.rows.length == 100);
    }),
  );

  test(
    'the page of the artists has their numbers, those of later rows too',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(
        more: (seed) async {
          for (var id = 201; id <= 260; id++) {
            await seed.artist(id, 'Wren');
            await seed.album(id, artistId: id, name: 'Nest');
            await seed.track('w$id', artistId: id, albumId: id);
          }
        },
      );
      final wrens = seeAll(MediaKind.artists, text: 'wren');
      await h.open(wrens);
      h.on(wrens).loadMore();
      final all = await h.pageShows(
        wrens,
        (state) => state.rows.length == 60 && state.isRead,
      );
      final last = all.rows.last.row as LibraryArtistRow;
      expect((last.id, last.facts!.albumCount), ('260', 1));
    }),
  );
}

void _playTests() {
  test(
    'Play all, Shuffle all and a tap ask for the whole list with its text, '
    'filter and order',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(hasMany: true);
      await h.open(_swarm);
      final asked = <PlayableList>[];
      Future<void> startEach(LibraryFilter filter) async {
        await h.run(h.on(_swarm).pressPlayAll);
        await h.run(h.on(_swarm).pressShuffleAll);
        await h.run(() => h.on(_swarm).tapRow(MediaKind.tracks, 'many-7'));
        final list = QueryList(
          ListQuery(
            kind: MediaKind.tracks,
            sort: LibrarySort.bestMatch,
            searchText: 'swarm',
            filter: filter,
          ),
        );
        asked.addAll([list, list, list]);
        expect(h.actions.lists, asked);
      }

      await startEach(LibraryFilter.all);
      h.on(_swarm).pressDownloaded();
      await h.pageShows(
        _swarm,
        (state) => state.isDownloadedOnly && state.isRead,
      );
      await startEach(LibraryFilter.downloaded);
      expect(h.actions.calls, [
        for (var i = 0; i < 2; i++) ...[
          'playList',
          'shuffleList',
          'playFrom many-7',
        ],
      ]);
    }),
  );
}

void _offTests() {
  test(
    'offline both buttons are off with a reason while nothing in the list '
    'plays, and on when something does',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(offline: true);
      final singles = seeAll(MediaKind.singles);
      final off = await h.open(singles);
      expect(
        (off.canPlay, off.playOffReason, off.canRefresh),
        (false, 'Nothing here plays offline.', false),
      );
      h.on(singles)
        ..pressPlayAll()
        ..pressShuffleAll();
      await h.container.pump();
      expect(h.actions.calls, isEmpty);

      await h.finishDownload('s1');
      final on = await h.pageShows(singles, (state) => state.canPlay);
      expect(on.playOffReason, isNull);
    }),
  );
}

void _filterTests() {
  test(
    'the filter starts as the page is opened, also with one turned off '
    'offline, and follows the connection from there',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(offline: true);
      final all = seeAll(MediaKind.tracks);
      expect((await h.open(all)).isDownloadedOnly, isFalse);
      h.goOnline();
      await h.pageShows(all, (state) => state.canRefresh);
      expect(h.page(all).isDownloadedOnly, isFalse);
      h.goOffline();
      await h.pageShows(all, (state) => state.isDownloadedOnly);

      final saved = seeAll(MediaKind.tracks, downloadedOnly: true);
      expect((await h.open(saved)).names, ['Moth Light']);
      h.goOnline();
      await h.pageShows(all, (state) => !state.isDownloadedOnly);
      expect(h.page(saved).isDownloadedOnly, isTrue);
    }),
  );
}

void _refreshTests() {
  test(
    'Refresh syncs once and then reads the page again with all its rows',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(hasMany: true);
      await h.open(_swarm);
      h.on(_swarm).loadMore();
      await h.pageShows(_swarm, (state) => state.rows.length == 100);
      final reads = h.reads.listReads;
      unawaited(h.on(_swarm).pressRefresh());
      unawaited(h.on(_swarm).pressRefresh());
      h.sync.userSyncs.single.complete(const NoSyncLine());
      await turnsUntil(() => h.reads.listReads > reads, reason: 'a read');
      expect(h.reads.listReads, reads + 1);
      expect(h.page(_swarm).rows, hasLength(100));
    }),
  );
}

void _keepTests() {
  test(
    'two pages above Search keep their own filter and rows while they are not '
    'drawn, and end when they are closed',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(hasMany: true);
      final moths = seeAll(MediaKind.tracks, downloadedOnly: true);
      final navigation = h.container.read(navigationCommandsProvider)
        ..selectTab(ShellTab.search)
        ..open(_destination(_swarm))
        ..open(_destination(moths));
      await h.search('moth');
      await h.open(_swarm);
      await h.open(moths);
      h.on(_swarm).loadMore();
      await h.pageShows(_swarm, (state) => state.rows.length == 100);
      h.on(moths).pressDownloaded();
      await h.pageShows(moths, (state) => state.rows.length == 4);
      expect(h.state.isDownloadedOnly, isFalse);

      h
        ..leavePage(_swarm)
        ..leavePage(moths);
      navigation.selectTab(ShellTab.home);
      h
        ..goOffline()
        ..goOnline()
        ..player.moveTo(1);
      await h.container.pump();

      expect(h.listenTo(_swarm).rows, hasLength(100));
      final others = h.listenTo(moths);
      expect((others.isDownloadedOnly, others.rows.length), (false, 4));

      h
        ..leavePage(_swarm)
        ..leavePage(moths);
      navigation.selectTab(ShellTab.search);
      closeTopPage(h.container);
      closeTopPage(h.container);
      await turnsUntil(
        () => !h.container.exists(searchSeeAllStateProvider(moths)),
        reason: 'the end of the page',
      );
      // Those of the four sections of Search stay.
      await turnsUntil(() => h.reads.openLists == 4, reason: 'its reads');
      expect(h.container.exists(searchSeeAllStateProvider(_swarm)), isFalse);
    }),
  );
}
