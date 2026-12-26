import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';

import '../../helpers/short_timers.dart';
import 'library_page_harness.dart';

const _empty = EmptyStatus(actions: [PageAction.uploadFiles]);
const _hidden = EmptyStatus(
  message: 'No downloaded singles',
  actions: [PageAction.browseServer],
);

void main() {
  _emptyTests();
  _hiddenTests();
  _failedTests();
}

void _emptyTests() {
  test(
    'an empty library offers Upload files only, also with the filter on, and '
    'that opens the uploads',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(isEmpty: true);
      h.listen();
      await h.shows((state) => state.status == _empty);
      h.commands.pressDownloaded();
      await h.shows(
        (state) => state.isDownloadedOnly && state.status == _empty,
      );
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

  test(
    'before a complete sync no tracks do not mean an empty library',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(
        isEmpty: true,
        hasSynced: false,
      );
      h.listen();
      await h.shows(
        (state) =>
            state.status ==
            const EmptyStatus(
              message: 'Your library has not synced to this device yet.',
            ),
      );
      h.commands.pressAction(PageAction.uploadFiles);
      expect(h.destinations, isEmpty);
    }),
  );
}

void _hiddenTests() {
  test(
    'Browse server is there only where the filter hides music, and turns it '
    'off',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(onDevice: const {});
      await h.open(MediaKind.singles);
      h.commands.submitSearchText('moth');
      const noResults = EmptyStatus(message: 'No results for “moth”.');
      await h.shows((state) => state.status == noResults);
      h.commands.pressDownloaded();
      // Moth is an album, and there is no such single.
      await h.shows(
        (state) => state.isDownloadedOnly && state.status == noResults,
      );
      expect(h.states.every((it) => it.status.actions.isEmpty), isTrue);
      h.commands.pressAction(PageAction.browseServer);
      expect(h.state.isDownloadedOnly, isTrue);

      h.commands.clearSearchText();
      await h.shows((state) => state.status == _hidden);
      h.commands.pressAction(PageAction.browseServer);
      expect((await h.showsRows(['Coral', 'Beam'])).isDownloadedOnly, isFalse);
    }),
  );

  test(
    'a pick whose own filter hides everything does not offer Browse server',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(onDevice: const {'s2', 's3'});
      await h.open();
      h.commands
        ..openWith(
          const OpenLibrary(tab: MediaKind.singles, pick: PickPurpose.download),
        )
        ..pressPickFilter();
      final state = await h.shows((state) => state.status is EmptyStatus);
      expect(
        state.status,
        const EmptyStatus(
          message: 'Everything here is already on this device.',
        ),
      );
    }),
  );
}

void _failedTests() {
  test(
    'after a failed read Shuffle downloaded shuffles every download, and Play '
    'offline turns the filter on',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(onDevice: const {'m2', 's3'});
      h.reads.areListsFailing = true;
      h.listen();
      ErrorStatus failedWith(List<PageAction> actions) => ErrorStatus(
        message: "Couldn't load your library.",
        canRetry: true,
        actions: actions,
      );
      await h.shows(
        (state) =>
            state.status ==
            failedWith(const [
              PageAction.playOffline,
              PageAction.shuffleDownloaded,
            ]),
      );
      await h.run(
        (commands) => commands.pressAction(PageAction.shuffleDownloaded),
      );
      expect(h.actions.calls, ['shuffleList']);
      expect(await h.startedTracks(), unorderedEquals(['m2', 's3']));

      h.commands.pressAction(PageAction.playOffline);
      await h.shows(
        (state) =>
            state.isDownloadedOnly &&
            state.status == failedWith(const [PageAction.shuffleDownloaded]),
      );
      h.commands.openWith(const OpenLibrary(pick: PickPurpose.download));
      await h.shows(
        (state) =>
            state.status == failedWith(const [PageAction.shuffleDownloaded]),
      );
    }),
  );
}
