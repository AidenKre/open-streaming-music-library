// What the Library page says in place of a list without rows.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/services/track_sync.dart';

import 'library_page_harness.dart';

const _noMusic = EmptyStatus(actions: [PageAction.uploadFiles]);
const _notSynced = EmptyStatus(
  message: 'Your library has not synced to this device yet.',
);

void main() {
  _emptyTabTests();
  _filterTests();
  _firstSyncTests();
  _partlySyncedTest();
  _partlySyncedFilterTests();
  _restoredServerTest();
}

Iterable<LoadStatus> _statusesOf(LibraryPageHarness h) =>
    h.states.map((state) => state.status);

void _emptyTabTests() {
  test('a library of three artists without a single says on Singles that it '
      'has none, and not that there is no music', () async {
    final h = await LibraryPageHarness.create();
    await h.removeFromLibrary(['s2', 's3']);
    h.listen();
    await h.showsRows(['Ann', 'Bo', 'Cy']);

    h.commands.pressTab(MediaKind.singles);
    await h.shows(
      (state) => state.status == const EmptyStatus(message: 'No singles yet'),
    );
    h.commands.pressDownloaded();
    await h.shows(
      (state) =>
          state.status == const EmptyStatus(message: 'No downloaded singles'),
    );
    h.commands.submitSearchText('dust');
    await h.shows(
      (state) =>
          state.status == const EmptyStatus(message: 'No results for “dust”.'),
    );
    expect(_statusesOf(h), isNot(contains(_noMusic)));
  });
}

void _filterTests() {
  test('offline with nothing downloaded each tab says which downloads are '
      'missing', () async {
    final h = await LibraryPageHarness.create(offline: true, onDevice: {});
    h.listen();
    for (final (tab, message) in const [
      (MediaKind.artists, 'No downloaded artists'),
      (MediaKind.albums, 'No downloaded albums'),
      (MediaKind.singles, 'No downloaded singles'),
      (MediaKind.tracks, 'No downloaded tracks'),
    ]) {
      h.commands.pressTab(tab);
      final missing = EmptyStatus(
        message: message,
        actions: const [PageAction.browseServer],
      );
      await h.shows((state) => state.status == missing);
    }
    expect(_statusesOf(h), isNot(contains(_noMusic)));
  });
}

void _firstSyncTests() {
  test('a library that has not synced yet says so, also to a search and with '
      'the filter on, and is without music only after a whole sync', () async {
    final h = await LibraryPageHarness.create(isEmpty: true, hasSynced: false);
    h.listen();
    await h.shows((state) => state.status == _notSynced);
    h.commands.submitSearchText('dust');
    await h.shows(
      (state) => state.searchText == 'dust' && state.status == _notSynced,
    );
    h.commands.pressDownloaded();
    await h.shows(
      (state) => state.isDownloadedOnly && state.status == _notSynced,
    );

    h.sync.set(const TrackSyncState(library: SyncingLine()));
    await h.shows((state) => state.status is LoadingStatus);
    expect(_statusesOf(h), isNot(contains(_noMusic)));

    await h.endFirstSync();
    await h.shows((state) => state.status == _noMusic);
  });
}

void _partlySyncedTest() {
  test('while only a part of the library has come, a search without a row does '
      'not say that there are no results', () async {
    final h = await LibraryPageHarness.create(hasSynced: false);
    h.listen();
    await h.showsRows(['Ann', 'Bo', 'Cy', 'Di']);

    h.commands.submitSearchText('later');
    await h.shows((state) => state.status == _notSynced);
    h.sync.set(const TrackSyncState(library: SyncingLine()));
    await h.shows((state) => state.status is LoadingStatus);

    await h.endFirstSync();
    await h.shows(
      (state) =>
          state.status == const EmptyStatus(message: 'No results for “later”.'),
    );
  });
}

void _partlySyncedFilterTests() {
  for (final offline in [false, true]) {
    test('${offline ? 'offline' : 'online while a sync runs'}, a partly synced '
        'library with nothing downloaded names the Downloaded filter and '
        'offers the server', () async {
      final h = await LibraryPageHarness.create(
        offline: offline,
        onDevice: {},
        hasSynced: false,
      );
      if (!offline) {
        h.sync.set(const TrackSyncState(library: SyncingLine()));
      }
      h.listen();
      if (!offline) h.commands.pressDownloaded();

      const hidden = EmptyStatus(
        message: 'No downloaded artists',
        actions: [PageAction.browseServer],
      );
      await h.shows((state) => state.status == hidden);
    });
  }
}

void _restoredServerTest() {
  test('after a server restored from a backup a library that was synced once '
      'still says that a search has no results', () async {
    final h = await LibraryPageHarness.create();
    await h.findServerRestored();
    h.listen();
    h.commands.submitSearchText('later');

    const noResults = EmptyStatus(message: 'No results for “later”.');
    await h.shows((state) => state.status == noResults);
  });
}
