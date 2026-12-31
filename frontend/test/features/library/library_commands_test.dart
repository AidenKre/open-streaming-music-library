import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../helpers/short_timers.dart';
import 'library_page_harness.dart';

const _ann = ArtistScope(artistId: 4);
const _moth = AlbumScope(artistId: 4, albumId: 23);

void main() {
  _awaitedPlayTest();
  _listTests();
  _unreadRowTests();
  _busyTests();
  _refusalTests();
  _offTests();
  _artistTests();
  _wholeLibraryTests();
  _noLibraryTests();
  _openTests();
  _menuTests();
  _rowActionTests();
  _filteredRowActionTests();
  _unplayableTrackTests();
  _rowDownloadTests();
}

void _listTests() {
  test(
    'Play all, Shuffle all and a tap on a track take the tab, the order, the '
    'text and the filter shown at that moment',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      final asked = <PlayableList>[];
      Future<void> playAndShuffle(ListQuery query) async {
        await h.shows((state) => state.isRead);
        await h.run((commands) => commands.pressPlayAll());
        await h.run((commands) => commands.pressShuffleAll());
        asked.addAll([QueryList(query), QueryList(query)]);
        expect(h.actions.lists, asked);
      }

      await playAndShuffle(ListQuery(kind: MediaKind.artists));

      await h.show(MediaKind.albums);
      h.commands.chooseSort(LibrarySort.year);
      await h.showsRows(['Air', 'Zinc', 'Moth']);
      await playAndShuffle(
        ListQuery(kind: MediaKind.albums, sort: LibrarySort.year),
      );

      await h.show(MediaKind.tracks);
      h.commands.submitSearchText(' moth ');
      await h.showsRows(['Dust', 'Ember']);
      final found = ListQuery(
        kind: MediaKind.tracks,
        sort: LibrarySort.album,
        searchText: 'moth',
      );
      await playAndShuffle(found);
      await h.run((commands) => commands.tapRow(h.id('Ember')));
      asked.add(QueryList(found));

      h.commands.pressDownloaded();
      await h.showsRows(['Dust']);
      final saved = ListQuery(
        kind: MediaKind.tracks,
        sort: LibrarySort.album,
        searchText: 'moth',
        filter: LibraryFilter.downloaded,
      );
      await playAndShuffle(saved);
      await h.run((commands) => commands.tapRow(h.id('Dust')));
      asked.add(QueryList(saved));

      expect(h.actions.lists, asked);
      expect(h.actions.calls, [
        for (var i = 0; i < 3; i++) ...['playList', 'shuffleList'],
        'playFrom m1',
        'playList',
        'shuffleList',
        'playFrom m2',
      ]);
    }),
  );
}

void _unreadRowTests() {
  test(
    'the list that is played is the whole one, however many rows are read, '
    'and a tap names the single it was on',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(hasMany: true);
      final page = (await h.open(MediaKind.singles)).rows.length;
      h.commands.chooseSort(LibrarySort.title);
      await h.shows((state) => state.sort == LibrarySort.title && state.isRead);
      final list = QueryList(ListQuery(kind: MediaKind.singles));
      await h.run((commands) => commands.pressPlayAll());

      h.commands.loadMore();
      await h.shows((state) => state.rows.length == 2 * page);
      // After 'Beam' and 'Coral' come 'Take 001' and so on.
      final number = 2 * page - 2;
      final title = 'Take ${'$number'.padLeft(3, '0')}';
      expect(h.state.names.last, title);
      await h.run((commands) => commands.tapRow(h.id(title)));
      expect(h.actions.calls, [
        'playList',
        'playFrom many-${manyCount - number}',
      ]);
      expect(h.actions.lists, [list, list]);
    }),
  );
}

void _busyTests() {
  for (final (name, answer) in <(String, void Function(Completer<void>))>[
    ('an answer', (gate) => gate.complete()),
    ('an error', (gate) => gate.completeError(StateError('no queue'))),
  ]) {
    test('while a start is out the page is busy and starts nothing else, '
        'until $name', () async {
      final h = await LibraryPageHarness.create();
      await h.open(MediaKind.tracks);
      final gate = Completer<void>();
      h.actions.startGate = gate.future;
      h.commands
        ..pressPlayAll()
        ..pressPlayAll();
      await h.shows((state) => state.isBusy);
      expect(h.state.shuffleLibrary!.isBusy, isFalse);
      h.commands
        ..pressPlayAll()
        ..pressShuffleAll()
        ..tapRow(h.id('Ember'))
        ..pressRowAction(h.id('Ember'), ItemActionKind.playNext)
        ..pressRowDownload(h.id('Ember'));
      await h.show(MediaKind.artists);
      h.commands
        ..pressPlayArtist(h.id('Ann'))
        ..pressShuffleArtist(h.id('Ann'));
      await h.container.pump();
      expect(h.state.isBusy, isTrue, reason: 'the start is still out');
      expect(h.actions.calls, ['playList']);

      answer(gate);
      await h.shows((state) => !state.isBusy);
      h.actions.startGate = null;
      await h.run((commands) => commands.pressShuffleAll());
      expect(h.actions.calls, ['playList', 'shuffleList']);
    });
  }
}

void _refusalTests() {
  test('a refused start is told once, in the words of the model, and changes '
      'nothing on the page', () async {
    final h = await LibraryPageHarness.create();
    final before = await h.open();
    final sentences = <String>[];
    for (final (outcome, sentence) in const [
      (RejectedEmpty(), 'Nothing to play here right now.'),
      (
        RejectedUnplayableOffline(isOffline: true),
        'Nothing here plays offline.',
      ),
      (Failed('no sound'), "Couldn't start playback."),
    ]) {
      h.actions.scopeOutcome = outcome;
      await h.run((commands) => commands.pressPlayAll());
      expect(h.toasts, sentences..add(sentence));
      expect(h.state, before);
    }
  });
}

void _offTests() {
  test(
    'offline both buttons are off, with the reason, while nothing in the list '
    'can play, until a download in the list ends',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(offline: true, onDevice: {});
      h.listen();
      h.commands
        ..pressDownloaded()
        ..submitSearchText('bo');
      await h.showsRows(['Bo']);
      void press() => h.commands
        ..pressPlayAll()
        ..pressShuffleAll();
      final off = await h.shows((state) => state.playOffReason != null);
      expect(off.playOffReason, 'Nothing here plays offline.');
      expect(off.canPlay, isFalse);
      press();

      await h.shows((state) => state.shuffleLibrary?.offReason != null);
      expect(
        h.state.shuffleLibrary,
        const LibraryShuffle(
          label: 'Shuffle downloaded',
          offReason: 'Nothing here plays offline.',
        ),
      );
      h.commands.pressShuffleLibrary();
      await h.container.pump();
      expect(h.actions.calls, isEmpty);
      await h.finishDownload('m1');
      await h.shows(
        (state) =>
            state.shuffleLibrary ==
            const LibraryShuffle(label: 'Shuffle downloaded'),
      );
      expect(h.state.canPlay, isFalse, reason: 'that one is not in the list');
      press();
      await h.container.pump();
      expect(h.actions.calls, isEmpty);

      await h.finishDownload('z1');
      final on = await h.shows((state) => state.canPlay);
      expect(on.playOffReason, isNull);
      await h.run((commands) => commands.pressPlayAll());
      await h.run((commands) => commands.pressShuffleAll());
      expect(h.actions.calls, ['playList', 'shuffleList']);
    }),
  );

  test('a server that gives this device nothing stops the playing, but '
      'neither turns the filter on nor stops a sync', () async {
    final h = await LibraryPageHarness.create(onDevice: {});
    await h.open();
    h.isServerBlocked = true;
    final state = await h.shows(
      (state) => !state.canPlay && state.shuffleLibrary?.offReason != null,
    );
    const reason = 'Unavailable until the server answers';
    expect(state.playOffReason, reason);
    expect(state.shuffleLibrary!.offReason, reason);
    expect(state.isDownloadedOnly, isFalse);
    expect(state.canRefresh, isTrue);
  });
}

void _artistTests() {
  test(
    'Play and Shuffle on an artist take the artist whatever the text and the '
    'order, and with the filter on only what is on this device of them',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      h.commands
        ..chooseSort(LibrarySort.dateAdded)
        ..submitSearchText('an');
      await h.showsRows(['Ann']);
      await h.shows((state) => state.isRead);
      await h.run((commands) => commands.pressPlayArtist(h.id('Ann')));
      await h.run((commands) => commands.pressShuffleArtist(h.id('Ann')));
      expect(h.actions.calls, ['play artist(4)', 'shuffle artist(4)']);

      h.actions.calls.clear();
      h.commands.pressDownloaded();
      await h.shows((state) => state.isDownloadedOnly && state.isRead);
      await h.run((commands) => commands.pressPlayArtist(h.id('Ann')));
      await h.run((commands) => commands.pressShuffleArtist(h.id('Ann')));
      expect(h.actions.calls, [
        'play artist(4) downloaded',
        'shuffle artist(4) downloaded',
      ]);
    }),
  );

  test(
    'offline an artist without a download is not started',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(offline: true);
      await h.open();
      h.commands.pressDownloaded();
      await h.showsRows(['Ann', 'Bo', 'Cy', 'Di']);
      await h.shows((state) => state.isRead);
      h.commands
        ..pressPlayArtist(h.id('Bo'))
        ..pressShuffleArtist(h.id('Bo'));
      await h.run((commands) => commands.pressPlayArtist(h.id('Ann')));
      expect(h.actions.calls, ['play artist(4)']);
    }),
  );
}

final _everyTrack = QueryList(ListQuery(kind: MediaKind.tracks));

void _wholeLibraryTests() {
  test(
    'Shuffle library takes the whole library whatever the page shows, and has '
    'another name offline',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open(MediaKind.albums);
      h.commands
        ..chooseSort(LibrarySort.year)
        ..submitSearchText('nobody')
        ..pressDownloaded();
      await h.shows(
        (state) => state.searchText == 'nobody' && state.isDownloadedOnly,
      );
      expect(
        h.state.shuffleLibrary,
        const LibraryShuffle(label: 'Shuffle library'),
      );
      await h.run((commands) => commands.pressShuffleLibrary());

      h.goOffline();
      await h.shows(
        (state) =>
            state.shuffleLibrary ==
            const LibraryShuffle(label: 'Shuffle downloaded'),
      );
      await h.run((commands) => commands.pressShuffleLibrary());
      expect(h.actions.calls, ['shuffleList', 'shuffleList']);
      expect(h.actions.lists, [_everyTrack, _everyTrack]);
    }),
  );

  test('Shuffle library pressed twice starts once, and is busy until the '
      'start has its answer', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    await h.shows((state) => state.shuffleLibrary != null);
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands
      ..pressShuffleLibrary()
      ..pressShuffleLibrary();
    await h.shows((state) => state.isBusy);
    expect(h.state.shuffleLibrary!.isBusy, isTrue);
    expect(h.actions.calls, ['shuffleList']);

    gate.complete();
    await h.shows((state) => !state.isBusy);
    expect(h.state.shuffleLibrary!.isBusy, isFalse);
  });
}

void _noLibraryTests() {
  test('Shuffle library is not there while the number of tracks is not '
      'known', () async {
    final h = await LibraryPageHarness.create();
    final answer = Completer<void>();
    h.reads.countsGate = answer.future;
    h.listen();
    await h.showsRows(['Ann', 'Bo', 'Cy', 'Di']);
    expect(h.state.shuffleLibrary, isNull);
    h.commands.pressShuffleLibrary();
    answer.complete();
    await h.shows((state) => state.shuffleLibrary != null);
    expect(h.actions.calls, isEmpty);
  });

  test('Shuffle library is not there in a library without tracks', () async {
    final h = await LibraryPageHarness.create(isEmpty: true);
    h.listen();
    final state = await h.shows((state) => state.counts.length == 4);
    expect(state.shuffleLibrary, isNull);
    h.commands.pressShuffleLibrary();
    await h.container.pump();
    expect(h.actions.calls, isEmpty);
  });
}

void _openTests() {
  test('a tap opens the artist or the album, also one that cannot play now, '
      'and the settings open', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    h.goOffline();
    await h.shows((state) => state.isDownloadedOnly);
    h.commands.pressDownloaded();
    await h.shows((state) => !state.isDownloadedOnly && state.isRead);
    h.commands
      ..tapRow(h.id('Ann'))
      ..tapRow(h.id('Bo'));
    await h.show(MediaKind.albums);
    h.commands
      ..tapRow(h.id('Moth'))
      ..tapRow(h.id('Air'))
      ..tapRow('no such row')
      ..pressSettings();
    expect(h.destinations, const [
      OpenArtist(_ann),
      OpenArtist(ArtistScope(artistId: 3)),
      OpenAlbum(_moth),
      OpenAlbum(AlbumScope(artistId: 2, albumId: 22)),
      OpenSettings(),
    ]);
    expect(h.actions.calls, isEmpty);
  });
}

void _menuTests() {
  test('a long press, a right click and More open the menu of the row where '
      'it was pressed', () async {
    final h = await LibraryPageHarness.create();
    h.listen();
    Rect at(double top) => Rect.fromLTWH(8, top, 300, 44);
    final expected = <Destination>[];
    for (final (tab, name, scope) in [
      (MediaKind.artists, 'Ann', _ann),
      (MediaKind.albums, 'Moth', _moth),
      (MediaKind.singles, 'Coral', await h.track('s3')),
      (MediaKind.tracks, 'Ember', await h.track('m1')),
    ]) {
      await h.show(tab);
      h.commands
        ..longPressRow(h.id(name), at(100))
        ..rightClickRow(h.id(name), at(200))
        ..pressRowMore(h.id(name), at(300))
        ..pressRowMore('no such row', at(400));
      expected.addAll([
        for (final top in [100.0, 200.0, 300.0])
          OpenItemMenu(LibraryItemSubject(scope), at(top)),
      ]);
      expect(h.destinations, expected, reason: tab.name);
    }
    expect(h.actions.calls, isEmpty);
  });
}

void _rowActionTests() {
  test('every row can be played next or added to the queue, and every other '
      'action does nothing', () async {
    final h = await LibraryPageHarness.create();
    h.listen();
    final offered = [for (final action in hoverActions) action.kind];
    for (final (tab, name, scope) in const [
      (MediaKind.artists, 'Ann', 'artist(4)'),
      (MediaKind.albums, 'Moth', 'album(4,23)'),
      (MediaKind.singles, 'Coral', 'track(s3)'),
      (MediaKind.tracks, 'Ember', 'track(m1)'),
    ]) {
      await h.show(tab);
      h.actions.calls.clear();
      for (final kind in ItemActionKind.values) {
        if (!offered.contains(kind)) {
          h.commands.pressRowAction(h.id(name), kind);
        }
      }
      for (final kind in offered) {
        await h.run((commands) => commands.pressRowAction(h.id(name), kind));
      }
      expect(h.actions.calls, hasLength(offered.length));
      expect(h.actions.calls, ['playNext $scope', 'addToQueue $scope']);
    }
    expect(h.destinations, isEmpty);
  });
}

void _filteredRowActionTests() {
  test('with the Downloaded filter on, an artist or album is queued with only '
      'what is on this device of it', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    h.commands.pressDownloaded();
    for (final (tab, name, scope) in const [
      (MediaKind.artists, 'Ann', 'artist(4)'),
      (MediaKind.albums, 'Moth', 'album(4,23)'),
    ]) {
      await h.show(tab);
      h.actions.calls.clear();
      for (final (:kind, label: _) in hoverActions) {
        await h.run((commands) => commands.pressRowAction(h.id(name), kind));
      }
      expect(h.actions.calls, [
        'playNext $scope downloaded',
        'addToQueue $scope downloaded',
      ]);
    }
  });
}

void _unplayableTrackTests() {
  test('offline a track that is not on the device is neither played nor '
      'queued', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    h.goOffline();
    await h.showsRows(['Ann']);
    h.commands.pressDownloaded();
    await h.shows((state) => !state.isDownloadedOnly);
    await h.show(MediaKind.tracks);
    expect(h.state.row('Ember').canPlay, isFalse);

    h.commands.tapRow(h.id('Ember'));
    await h.container.pump();
    for (final action in hoverActions) {
      h.commands.pressRowAction(h.id('Ember'), action.kind);
      await h.container.pump();
    }
    expect(h.actions.calls, isEmpty);
    expect(h.toasts, isEmpty);

    await h.run((commands) => commands.tapRow(h.id('Dust')));
    expect(h.actions.calls, ['playFrom m2']);
  });
}

void _rowDownloadTests() {
  test('a track or single that is not on the device can be downloaded, and '
      'nothing else', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    h.commands.pressRowDownload(h.id('Bo'));
    await h.show(MediaKind.albums);
    h.commands.pressRowDownload(h.id('Zinc'));
    await h.show(MediaKind.tracks);
    h.commands.pressRowDownload(h.id('Dust'));
    await h.run((commands) => commands.pressRowDownload(h.id('Ember')));
    await h.show(MediaKind.singles);
    await h.run((commands) => commands.pressRowDownload(h.id('Beam')));
    expect(h.actions.calls, ['download track(m1)', 'download track(s2)']);
    expect(h.toasts, ['Download queued.', 'Download queued.']);
  });
}

void _awaitedPlayTest() {
  test('online, Play stays on through a new tab, search text and filter while '
      'the database has yet to answer', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    h.states.clear();

    await h.show(MediaKind.albums);
    h.commands.submitSearchText('moth');
    await h.showsRows(['Moth']);
    h.commands.pressDownloaded();
    await h.shows((state) => state.isDownloadedOnly && state.isRead);

    expect(h.states.map((state) => state.canPlay), everyElement(isTrue));
  });
}
