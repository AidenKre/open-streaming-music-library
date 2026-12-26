import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/short_timers.dart';
import 'search_harness.dart';

const _hiddenByFilter = EmptyStatus(
  message: 'No results for “moth”.',
  actions: [PageAction.browseServer],
);

void main() {
  _emptyLibraryTests();
  _notSyncedTests();
  _partlySyncedTests();
  _noResultTests();
  _nothingDownloadedTests();
  _errorTests();
}

void _emptyLibraryTests() {
  test(
    'an empty library offers Upload files and nothing else, with and without '
    'a text and with the filter on',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(isEmpty: true);
      const card = EmptyStatus(actions: [PageAction.uploadFiles]);
      h.listen();
      await h.shows((state) => state.status == card);
      expect((await h.search('moth')).status, card);
      h.commands.pressDownloaded();
      final state = await h.shows(
        (state) => state.isDownloadedOnly && state.isRead,
      );
      expect(state.status, card);

      // Not on this card.
      h.commands
        ..pressAction(PageAction.browseServer)
        ..pressAction(PageAction.shuffleDownloaded);
      await h.container.pump();
      expect(h.state.isDownloadedOnly, isTrue);
      expect(h.actions.calls, isEmpty);
      h.commands.pressAction(PageAction.uploadFiles);
      expect(h.destinations, const [OpenUploads()]);
    }),
  );
}

void _notSyncedTests() {
  test(
    'before a complete sync no tracks do not mean an empty library',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(isEmpty: true, hasSynced: false);
      h.listen();
      const card = EmptyStatus(
        message: 'Your library has not synced to this device yet.',
      );
      await h.shows((state) => state.status == card);
      expect((await h.search('moth')).status, card);
      h.commands.pressAction(PageAction.uploadFiles);
      expect(h.destinations, isEmpty);

      h.sync.set(const TrackSyncState(library: SyncingLine()));
      await h.shows((state) => state.status == const LoadingStatus());
    }),
  );
}

void _partlySyncedTests() {
  test(
    'before a complete sync a text without a match does not mean no results, '
    'but a match the filter hides is offered',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(
        onDevice: const {'z1'},
        hasSynced: false,
      );
      h.listen();
      h.commands.submitSearchText('later');
      await h.shows(
        (state) =>
            state.status ==
            const EmptyStatus(
              message: 'Your library has not synced to this device yet.',
            ),
      );

      h.sync.set(const TrackSyncState(library: SyncingLine()));
      await h.shows((state) => state.status == const LoadingStatus());

      h.commands
        ..pressDownloaded()
        ..submitSearchText('moth');
      await h.shows((state) => state.status == _hiddenByFilter);
    }),
  );
}

void _noResultTests() {
  test(
    'a text without a match says so; Browse server stands there only when the '
    'filter hides matches, and turns it off',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(onDevice: const {'z1'});
      expect(
        (await h.search('nobody')).status,
        const EmptyStatus(message: 'No results for “nobody”.'),
      );
      h.commands.pressDownloaded();
      await h.shows((state) => state.isDownloadedOnly && state.isRead);
      expect(
        h.state.status,
        const EmptyStatus(message: 'No results for “nobody”.'),
      );
      h.commands.pressAction(PageAction.browseServer);
      expect(h.state.isDownloadedOnly, isTrue);

      h.commands.submitSearchText('moth');
      await h.shows((state) => state.status == _hiddenByFilter);
      h.commands.pressAction(PageAction.browseServer);
      final all = await h.shows((state) => state.isRead);
      expect(all.isDownloadedOnly, isFalse);
      expect(all.section(MediaKind.tracks).count, 4);
    }),
  );

  test(
    'a See all page offers Browse server for the matches of its own kind',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      final singles = seeAll(MediaKind.singles, downloadedOnly: true);
      h.listenTo(singles);
      await h.pageShows(singles, (state) => state.status == _hiddenByFilter);
      h.on(singles).pressAction(PageAction.browseServer);
      final all = await h.pageShows(singles, (state) => state.isRead);
      expect(all.isDownloadedOnly, isFalse);
      expect(all.names, ['Little Moth']);

      final none = seeAll(
        MediaKind.singles,
        text: 'light',
        downloadedOnly: true,
      );
      expect(
        (await h.open(none)).status,
        const EmptyStatus(message: 'No results for “light”.'),
      );
    }),
  );
}

void _nothingDownloadedTests() {
  test(
    'before a search the filter offers Browse server when nothing is '
    'downloaded, and no card when something is',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(onDevice: const {}, offline: true);
      h.listen();
      await h.shows(
        (state) =>
            state.status ==
            const EmptyStatus(actions: [PageAction.browseServer]),
      );
      await h.finishDownload('m1');
      await h.shows((state) => state.status == const ReadyStatus());
      expect(h.state.isDownloadedOnly, isTrue);
    }),
  );
}

void _errorTests() {
  test(
    'a search that cannot be read offers what plays offline only when '
    'something is downloaded, and Play offline only while the filter is off',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      h.reads.areListsFailing = true;
      h.listen();
      h.commands.submitSearchText('moth');
      ErrorStatus failed(List<PageAction> actions) => ErrorStatus(
        message: "Couldn't load your library.",
        canRetry: true,
        actions: actions,
      );
      await h.shows(
        (state) =>
            state.status ==
            failed([PageAction.playOffline, PageAction.shuffleDownloaded]),
      );
      await h.run(() => h.commands.pressAction(PageAction.shuffleDownloaded));
      expect(h.actions.calls, ['shuffleList']);
      expect(h.actions.lists, [
        QueryList(
          ListQuery(kind: MediaKind.tracks, filter: LibraryFilter.downloaded),
        ),
      ]);

      h.commands.pressAction(PageAction.playOffline);
      final filtered = await h.shows(
        (state) =>
            state.status == failed([PageAction.shuffleDownloaded]) &&
            state.isDownloadedOnly,
      );
      h.commands.pressAction(PageAction.playOffline);
      expect(h.state, filtered);

      await h.removeDownload('m1');
      await h.shows((state) => state.status == failed([]));
    }),
  );
}
