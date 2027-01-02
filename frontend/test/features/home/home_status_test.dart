import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'home_harness.dart';

const _notSynced = 'Your library has not synced to this device yet.';
const _empty = EmptyStatus(actions: [PageAction.uploadFiles]);
const _downloadActions = [PageAction.playOffline, PageAction.shuffleDownloaded];

void main() {
  _firstSyncTests();
  _emptyTests();
  _unreachableTests();
}

void _firstSyncTests() {
  group('before the first sync', () {
    test(
      'before the first sync the card has no number and Retry sync syncs',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(isEmpty: true, hasSynced: false);
        await h.shows(
          (state) =>
              state.status ==
              const EmptyStatus(
                message: _notSynced,
                actions: [PageAction.retrySync],
              ),
        );
        expect(h.state.trackCount, isNull);
        expect(h.state.albumCount, isNull);
        expect(h.state.shuffleLibrary, isNull);
        h.commands
          ..pressAction(PageAction.uploadFiles)
          ..pressAction(PageAction.retrySync);
        expect(h.destinations, isEmpty);
        expect(h.sync.userSyncs, hasLength(1));
      }),
    );

    test(
      'the first sync counts the tracks saved so far, and the numbers come '
      'with its end and follow a later one',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(isEmpty: true, hasSynced: false);
        h.sync.set(const TrackSyncState(library: SyncingLine()));
        await h.shows((state) => state.status == const LoadingStatus(done: 0));
        await h.seedAll();
        await h.shows((state) => state.status == const LoadingStatus(done: 3));
        expect(h.state.trackCount, isNull);
        expect(h.state.albumCount, isNull);
        await h.endFirstSync();
        await h.shows(
          (state) =>
              state.status == const ReadyStatus() &&
              state.trackCount == 3 &&
              state.albumCount == 1,
        );
        await h.addTrack('d');
        await h.shows((state) => state.trackCount == 4);
      }),
    );
  });
}

void _emptyTests() {
  group('cards of a synced library', () {
    test(
      'an empty library offers Upload files and nothing else, also with the '
      'filter on',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(isEmpty: true);
        await h.shows((state) => state.status == _empty);
        h.commands.pressDownloadedChip();
        await h.shows(
          (state) => state.isDownloadedOnly && state.status == _empty,
        );
        h.commands
          ..pressAction(PageAction.browseServer)
          ..pressAction(PageAction.uploadFiles);
        expect(h.destinations, const [OpenUploads()]);
        expect(h.state.isDownloadedOnly, isTrue);
      }),
    );

    test(
      'music behind the filter offers Browse server, which turns it off',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(onDevice: const {});
        await h.shows((state) => state.status == const ReadyStatus());
        h.commands.pressDownloadedChip();
        await h.shows(
          (state) =>
              state.status ==
              const EmptyStatus(
                message: 'No downloaded music',
                actions: [PageAction.browseServer],
              ),
        );
        h.commands.pressAction(PageAction.browseServer);
        await h.shows(
          (state) =>
              !state.isDownloadedOnly && state.status == const ReadyStatus(),
        );
      }),
    );
  });
}

void _unreachableTests() {
  group('cards without a server or a library', () {
    test(
      'offline before the first sync it offers the downloads, and no retry',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(offline: true, hasSynced: false);
        const card = ErrorStatus(
          message: _notSynced,
          canRetry: false,
          actions: _downloadActions,
        );
        await h.shows(
          (state) => state.status == card && state.shuffleLibrary != null,
        );
        h.commands.pressAction(PageAction.playOffline);
        expect(h.destinations, const [OpenLibrary(downloadedOnly: true)]);
        final start = Completer<void>();
        h.actions.startGate = start.future;
        h.commands.pressAction(PageAction.shuffleDownloaded);
        await h.reaches(h.actions.calls, 1);
        expect(h.actions.calls, ['shuffleList']);
        expect(h.actions.lists, [downloadedLibrary]);
        expect(h.state.shuffleLibrary!.isBusy, isFalse);
        start.complete();
      }),
    );

    test(
      'a library that cannot be read can be tried again online only',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.reads.isCountFailing = isEveryTrack;
        const online = ErrorStatus(
          message: "Couldn't load your library.",
          canRetry: true,
          actions: _downloadActions,
        );
        await h.shows((state) => state.status == online);
        h.goOffline();
        await h.shows(
          (state) =>
              state.status ==
              const ErrorStatus(
                message: "Couldn't load your library.",
                canRetry: false,
                actions: _downloadActions,
              ),
        );
        h.goOnline();
        await h.shows((state) => state.status == online);
        // Past the reads that Riverpod repeats at once; its next one is more
        // than a second away.
        await pumpEventQueue(times: 50);
        h.reads.isCountFailing = (_) => false;
        unawaited(h.commands.pressRefresh());
        await turnsUntil(
          () => h.state.status == const ReadyStatus(),
          reason: 'Try again to read the library, not ${h.state.status}',
          limit: const Duration(milliseconds: 500),
        );
      }),
    );
  });
}
