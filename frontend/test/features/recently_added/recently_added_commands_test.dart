import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';

import '../../helpers/queued_toasts.dart';
import 'recently_added_harness.dart';

void main() {
  _listTests();
  _tapTests();
  _busyTests();
  _offTests();
  _openTests();
  _settingsTests();
  _filteredMenuTests();
  _rowActionTests();
  _unplayableRowTests();
  _downloadTests();
}

QueryList _list(
  MediaKind kind, {
  LibrarySort sort = LibrarySort.dateAdded,
  LibraryFilter filter = LibraryFilter.all,
}) => QueryList(ListQuery(kind: kind, sort: sort, filter: filter));

void _listTests() {
  test('on All, Play and Shuffle take the whole list of tracks, the newest '
      'first, with the filter, and nothing else', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    await h.run((commands) => commands.pressPlayAll());
    await h.run((commands) => commands.pressShuffleAll());
    final all = _list(MediaKind.tracks);
    expect(h.actions.lists, [all, all]);
    expect(await h.startedTracks(), [
      ...['z1', 'y1', 'x1', 'w1', 'v1', 'u1'],
      ...['t1', 's1', 'r1', 'p1', 'q1', 'o1'],
    ]);

    h.commands().pressDownloaded();
    await h.shows((state) => state.isDownloadedOnly && state.isRead);
    await h.run((commands) => commands.pressPlayAll());
    await h.run((commands) => commands.pressShuffleAll());
    final saved = _list(MediaKind.tracks, filter: LibraryFilter.downloaded);
    expect(h.actions.lists, [all, all, saved, saved]);
    expect(await h.startedTracks(), ['w1', 'q1', 'o1']);
    expect(h.actions.calls, [
      ...['playList', 'shuffleList', 'playList', 'shuffleList'],
    ]);
  });

  test('on a tab they take the list of that tab in its order', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    for (final kind in MediaKind.values) {
      await h.show(kind);
      h.commands().chooseSort(LibrarySort.title);
      await h.shows(
        (state) => state.list.sort == LibrarySort.title && state.isRead,
      );
      await h.run((commands) => commands.pressPlayAll());
      await h.run((commands) => commands.pressShuffleAll());
      final list = _list(kind, sort: LibrarySort.title);
      expect(h.actions.lists, [list, list], reason: kind.name);
      h.actions.lists.clear();
    }
  });
}

void _tapTests() {
  test('a tap plays the whole list the row stands in from that track, also '
      'what All does not show of it', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    await h.open(homeSection);
    const singles = ['x1', 't1', 's1', 'p1', 'q1'];
    const tracks = [
      ...['z1', 'y1', 'x1', 'w1', 'v1', 'u1'],
      ...['t1', 's1', 'r1', 'p1', 'q1', 'o1'],
    ];
    // 'Ash' is a row of both sections.
    for (final (page, kind, queue) in [
      (allPage, MediaKind.singles, singles),
      (allPage, MediaKind.tracks, tracks),
      (homeSection, MediaKind.tracks, tracks),
    ]) {
      final id = h.state(page).id(kind, 'Ash');
      await h.run((commands) => commands.tapRow(kind, id), page: page);
      expect(h.actions.calls.last, 'playFrom s1');
      expect(h.actions.lists.last, _list(kind));
      expect(await h.startedTracks(), queue);
    }

    await h.show(MediaKind.singles);
    h.commands().chooseSort(LibrarySort.year);
    await h.showsRows(['Kelp', 'Jade', 'Ash', 'Breeze', 'Fog']);
    await h.run((commands) => commands.tapRow(MediaKind.singles, 's1'));
    expect(h.actions.calls.last, 'playFrom s1');
    expect(await h.startedTracks(), ['p1', 'q1', 's1', 't1', 'x1']);
  });
}

void _busyTests() {
  test('while a start is out the page is busy and starts nothing else, and a '
      'refusal is told in the words of the model', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands()
      ..pressPlayAll()
      ..pressPlayAll();
    await h.shows((state) => state.isBusy);
    h.commands()
      ..pressShuffleAll()
      ..tapRow(MediaKind.tracks, 'z1')
      ..pressRowAction(MediaKind.albums, '4', ItemActionKind.playNext)
      ..pressRowDownload(MediaKind.tracks, 'z1');
    await h.show(MediaKind.albums);
    expect(h.state().isBusy, isTrue, reason: 'the start is still out');
    expect(h.actions.calls, ['playList']);

    gate.completeError(StateError('no queue'));
    await h.shows((state) => !state.isBusy);
    expect(
      queuedToasts(h.container).single.message,
      "Couldn't start playback.",
    );
    h.actions.startGate = null;
    await h.run((commands) => commands.pressShuffleAll());
    expect(h.actions.calls, ['playList', 'shuffleList']);
  });
}

void _offTests() {
  test('offline both buttons are off, with the reason, until something in the '
      'list can play', () async {
    final h = await RecentlyAddedHarness.create(offline: true, onDevice: {});
    h.listen();
    h.commands().pressDownloaded();
    await h.show(MediaKind.singles);
    void press() => h.commands()
      ..pressPlayAll()
      ..pressShuffleAll()
      ..tapRow(MediaKind.singles, 'x1');
    expect(h.state().canPlay, isFalse);
    expect(h.state().playOffReason, 'Nothing here plays offline.');
    press();
    await h.finishDownload('z1');
    await h.container.pump();
    expect(h.state().canPlay, isFalse, reason: 'that one is no single');
    press();
    await h.container.pump();
    expect(h.actions.calls, isEmpty);

    await h.finishDownload('t1');
    final on = await h.shows((state) => state.canPlay);
    expect(on.playOffReason, isNull);
    await h.run((commands) => commands.pressPlayAll());
    expect(h.actions.calls, ['playList']);

    final single = await RecentlyAddedHarness.create(
      offline: true,
      onDevice: {'x1'},
    );
    single.listen();
    await single.shows((state) => state.canPlay);
  });

  test('a server that does not answer has its own reason, and neither turns '
      'the filter on nor stops a sync', () async {
    final h = await RecentlyAddedHarness.create(onDevice: {});
    await h.open();
    h.isServerBlocked = true;
    final state = await h.shows((state) => state.playOffReason != null);
    expect(state.playOffReason, 'Unavailable until the server answers');
    expect(state.isDownloadedOnly, isFalse);
    expect(state.canRefresh, isTrue);
  });
}

void _openTests() {
  test('a tap opens the artist or album of its section, though both have one '
      'id, and each way to ask for the menu opens it at the row', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    const di = ArtistScope(artistId: 4);
    const cove = AlbumScope(artistId: 7, albumId: 4);
    h.commands()
      ..tapRow(MediaKind.artists, '4')
      ..tapRow(MediaKind.albums, '4')
      ..tapRow(MediaKind.artists, 'no such row');
    expect(h.destinations, const [OpenArtist(di), OpenAlbum(cove)]);

    Rect at(double top) => Rect.fromLTWH(8, top, 300, 44);
    h.commands()
      ..longPressRow(MediaKind.artists, '4', at(100))
      ..rightClickRow(MediaKind.albums, '4', at(200))
      ..pressRowMore(MediaKind.singles, 'x1', at(300))
      ..pressRowMore(MediaKind.singles, 'z1', at(400));
    expect(h.destinations.skip(2), [
      OpenItemMenu(const LibraryItemSubject(di), at(100)),
      OpenItemMenu(const LibraryItemSubject(cove), at(200)),
      OpenItemMenu(LibraryItemSubject(await h.track('x1')), at(300)),
    ]);
    expect(h.actions.calls, isEmpty);
  });
}

void _settingsTests() {
  test('the button of a restored server opens Settings', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    h.commands().pressSettings();
    expect(h.destinations, const [OpenSettings()]);
  });
}

void _rowActionTests() {
  test('a row is played next or queued, with the filter on only what is on '
      'the device of it, and every other action does nothing', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    for (final kind in ItemActionKind.values) {
      if (hoverActions.every((offered) => offered.kind != kind)) {
        h.commands().pressRowAction(MediaKind.albums, '4', kind);
      }
    }
    await h.run(
      (commands) => commands.pressRowAction(
        MediaKind.artists,
        '4',
        ItemActionKind.playNext,
      ),
    );
    await h.run(
      (commands) => commands.pressRowAction(
        MediaKind.tracks,
        'z1',
        ItemActionKind.addToQueue,
      ),
    );
    h.commands().pressDownloaded();
    await h.shows((state) => state.isDownloadedOnly && state.isRead);
    await h.run(
      (commands) => commands.pressRowAction(
        MediaKind.albums,
        '4',
        ItemActionKind.addToQueue,
      ),
    );
    expect(h.actions.calls, [
      'playNext artist(4)',
      'addToQueue track(z1)',
      'addToQueue album(7,4) downloaded',
    ]);
  });
}

void _unplayableRowTests() {
  test('offline a row that has nothing on the device is neither played next '
      'nor queued', () async {
    final h = await RecentlyAddedHarness.create(offline: true);
    h.listen();
    h.commands().pressDownloaded();
    await h.shows((state) => !state.isDownloadedOnly && state.isRead);
    // Only the last one, Dune, has a track on the device.
    await h.run(
      (commands) => commands
        ..pressRowAction(MediaKind.albums, '5', ItemActionKind.playNext)
        ..pressRowAction(MediaKind.tracks, 'z1', ItemActionKind.addToQueue)
        ..pressRowAction(MediaKind.albums, '3', ItemActionKind.playNext),
    );
    expect(h.actions.calls, ['playNext album(4,3)']);
  });
}

void _downloadTests() {
  test('only a track or single that is not on the device can be '
      'downloaded', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    h.commands()
      ..pressRowDownload(MediaKind.albums, '5')
      ..pressRowDownload(MediaKind.tracks, 'w1');
    await h.run(
      (commands) => commands.pressRowDownload(MediaKind.singles, 'x1'),
    );
    expect(h.actions.calls, ['download track(x1)']);
    expect(queuedToasts(h.container).single.message, 'Download queued.');
  });
}

void _filteredMenuTests() {
  test('the menu of a row takes only what is on the device while the filter is '
      'on', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    h.commands().pressDownloaded();
    await h.shows((state) => state.isDownloadedOnly && state.isRead);
    h.commands().pressRowMore(MediaKind.albums, '4', .zero);
    const cove = AlbumScope(artistId: 7, albumId: 4);
    expect(h.destinations, const [
      OpenItemMenu(LibraryItemSubject(cove, downloadedOnly: true), .zero),
    ]);
  });
}
