import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/search/search_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import '../../repositories/catalog_seed.dart';
import 'search_harness.dart';

const _anchor = Rect.fromLTWH(10, 20, 300, 56);

void main() {
  _tapTests();
  _openTests();
  _filteredMenuTests();
  _seeAllOfflineTests();
  _rowActionTests();
}

/// Six tracks called 'Reef 1' to 'Reef 6', of which the section has room for
/// the first five.
Future<void> _reef(CatalogSeed seed) async {
  await seed.artist(50, 'Ora');
  await seed.album(50, artistId: 50, name: 'Tide');
  for (var n = 1; n <= 6; n++) {
    await seed.track('r$n', title: 'Reef $n', artistId: 50, albumId: 50);
  }
}

void _tapTests() {
  test(
    'a tap on a track or single plays the rows of its section from that one '
    'on, and one that cannot play starts nothing',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(more: _reef);
      await h.search('reef');
      await h.run(() => h.commands.tapRow(MediaKind.tracks, 'r3'));
      await h.search('moth');
      await h.run(() => h.commands.tapRow(MediaKind.singles, 's1'));
      await h.run(() => h.commands.tapRow(MediaKind.tracks, 's1'));
      const calls = [
        'playFromList r1,r2,r3,r4,r5 @2 search',
        'playFromList s1 @0 search',
        'playFromList m1,m2,s1,a1 @2 search',
      ];
      expect(h.actions.calls, calls);

      h.goOffline();
      h.commands.pressDownloaded();
      await h.shows((state) => !state.canRefresh && state.isRead);
      h.commands
        // Neither is on this device, nor is a row of the section.
        ..tapRow(MediaKind.tracks, 's1')
        ..tapRow(MediaKind.singles, 'm1');
      await h.container.pump();
      expect(h.actions.calls, calls);
    }),
  );
}

void _openTests() {
  test(
    'a tap on an artist or album opens its page, also when both have the same '
    'id, and each way to the menu opens that of the row',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      const ann = ArtistScope(artistId: 9);
      const moth = AlbumScope(artistId: 9, albumId: 9);
      final dust = await h.track('m2');
      await h.search('ann');
      h.commands
        ..tapRow(MediaKind.artists, '9')
        ..tapRow(MediaKind.albums, '9')
        ..longPressRow(MediaKind.artists, '9', _anchor)
        ..rightClickRow(MediaKind.albums, '9', _anchor)
        ..pressRowMore(MediaKind.tracks, 'm2', _anchor)
        ..pressRowMore(MediaKind.singles, 'm2', _anchor);
      expect(h.destinations, [
        const OpenArtist(ann),
        const OpenAlbum(moth),
        const OpenItemMenu(LibraryItemSubject(ann), _anchor),
        const OpenItemMenu(LibraryItemSubject(moth), _anchor),
        OpenItemMenu(LibraryItemSubject(dust), _anchor),
      ]);
    }),
  );

  test(
    'See all opens the page of its kind with the text and the filter, only '
    'where there are more matches',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(more: _reef);
      await h.search('reef');
      h.commands
        ..pressSeeAll(MediaKind.albums)
        ..pressSeeAll(MediaKind.tracks);
      const search = SearchSeeAll(MediaKind.tracks, query: 'reef');
      expect(h.destinations, const [OpenSeeAll(search)]);

      for (var n = 1; n <= 6; n++) {
        await h.finishDownload('r$n');
      }
      h.commands.pressDownloaded();
      await h.shows(
        (state) =>
            state.isDownloadedOnly &&
            state.isRead &&
            state.section(MediaKind.tracks).count == 6,
      );
      h.commands.pressSeeAll(MediaKind.tracks);
      expect(
        h.destinations.last,
        const OpenSeeAll(search, downloadedOnly: true),
      );
    }),
  );
}

void _filteredMenuTests() {
  test(
    'the menu of a row takes only what is on the device while the filter is on',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('moth');
      h.commands.pressDownloaded();
      await h.shows((state) => state.isDownloadedOnly && state.isRead);
      h.commands.pressRowMore(MediaKind.albums, '9', _anchor);
      const moth = AlbumScope(artistId: 9, albumId: 9);
      expect(h.destinations, const [
        OpenItemMenu(LibraryItemSubject(moth, downloadedOnly: true), _anchor),
      ]);
    }),
  );
}

void _seeAllOfflineTests() {
  test(
    'a filter that only being offline turned on goes off again on the page of '
    'See all, one the user chose stays',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(offline: true, more: _reef);
      for (var n = 1; n <= 6; n++) {
        await h.finishDownload('r$n');
      }
      Future<SearchSeeAllPage> seeAllTracks() async {
        await h.search('reef');
        h.commands.pressSeeAll(MediaKind.tracks);
        final opened = h.destinations.last as OpenSeeAll;
        return (
          search: opened.kind as SearchSeeAll,
          downloadedOnly: opened.downloadedOnly,
          isFilteredByOffline: opened.isFilteredByOffline,
        );
      }

      final byOffline = await seeAllTracks();
      expect((await h.open(byOffline)).isDownloadedOnly, isTrue);
      h.commands
        ..pressDownloaded()
        ..pressDownloaded();
      final byUser = await seeAllTracks();
      expect((await h.open(byUser)).isDownloadedOnly, isTrue);

      h.goOnline();
      await h.pageShows(byOffline, (state) => !state.isDownloadedOnly);
      await h.pageShows(byUser, (state) => state.canRefresh);
      expect(h.page(byUser).isDownloadedOnly, isTrue);
    }),
  );
}

void _rowActionTests() {
  test(
    'the hover actions queue the row, with the filter on only what is '
    'downloaded of it, one at a time',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('moth');
      final gate = Completer<void>();
      h.actions.startGate = gate.future;
      h.commands.pressRowAction(MediaKind.albums, '9', ItemActionKind.playNext);
      await h.shows((state) => state.isBusy);
      h.commands.pressRowAction(
        MediaKind.artists,
        '8',
        ItemActionKind.addToQueue,
      );
      gate.complete();
      await h.shows((state) => !state.isBusy);

      h.commands
        ..pressRowAction(MediaKind.albums, '9', ItemActionKind.getInfo)
        ..pressDownloaded();
      await h.shows((state) => state.isDownloadedOnly && state.isRead);
      await h.run(
        () => h.commands.pressRowAction(
          MediaKind.albums,
          '9',
          ItemActionKind.addToQueue,
        ),
      );
      expect(h.actions.calls, [
        'playNext album(9,9)',
        'addToQueue album(9,9) downloaded',
      ]);
    }),
  );

  test(
    'offline the hover actions queue only a row that has something to play',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(offline: true);
      h.listen();
      h.commands.pressDownloaded();
      final state = await h.search('moth');
      expect(state.isDownloadedOnly, isFalse);
      h.commands
        ..pressRowAction(MediaKind.singles, 's1', ItemActionKind.playNext)
        ..pressRowAction(MediaKind.artists, '8', ItemActionKind.addToQueue);
      await h.container.pump();
      expect(h.actions.calls, isEmpty);
      await h.run(
        () => h.commands.pressRowAction(
          MediaKind.tracks,
          'm1',
          ItemActionKind.playNext,
        ),
      );
      expect(h.actions.calls, ['playNext track(m1)']);
    }),
  );

  test(
    'a row downloads its track, unless that is on this device already',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('moth');
      h.commands.pressRowDownload(MediaKind.tracks, 'm1');
      h.commands.pressRowDownload(MediaKind.singles, 's1');
      await turnsUntil(() => !h.state.isBusy, reason: 'the download');
      expect(h.actions.calls, ['download track(s1)']);
    }),
  );
}
