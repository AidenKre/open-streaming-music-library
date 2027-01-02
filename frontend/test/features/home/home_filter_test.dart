import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/search/search_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';

import '../../helpers/short_timers.dart';
import 'home_harness.dart';

void main() {
  _connectionTests();
  _handedOnTests();
}

void _connectionTests() {
  group('the filter and the connection', () {
    test(
      'going offline turns the filter on and coming back turns it off, for '
      'Home and its sections',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.goOffline();
        await h.shows((state) => state.isDownloadedOnly);
        await h.reaches(h.added.calls, 1);
        h.commands.pressRecentlyAdded();
        expect(h.destinations, const [OpenRecentlyAdded(downloadedOnly: true)]);
        h.goOnline();
        await h.shows((state) => !state.isDownloadedOnly);
        await h.reaches(h.added.calls, 2);
        const handed = ['downloaded only true', 'downloaded only false'];
        expect(h.added.calls, handed);
        expect(h.played.calls, handed);
        expect(h.suggested.calls, handed);
      }),
    );

    test(
      'turned off while offline it stays off, also when the library changes',
      withoutShortWaits(() async {
        final h = await HomeHarness.create(offline: true);
        await h.shows((state) => state.isDownloadedOnly);
        await h.reaches(h.added.calls, 1);
        h.commands.pressDownloadedChip();
        await h.shows((state) => !state.isDownloadedOnly);
        await h.addTrack('d');
        await h.shows((state) => state.trackCount == 4);
        expect(h.state.isDownloadedOnly, isFalse);
        h.goOnline();
        await h.shows((state) => state.canRefresh);
        expect(h.state.isDownloadedOnly, isFalse);
        expect(h.added.calls, [
          'downloaded only true',
          'downloaded only false',
        ]);
      }),
    );

    test(
      'coming online leaves on what the user turned on',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.commands.pressDownloadedChip();
        await h.shows((state) => state.isDownloadedOnly);
        h.goOffline();
        await h.shows((state) => !state.canRefresh);
        h.goOnline();
        await h.shows((state) => state.canRefresh);
        expect(h.state.isDownloadedOnly, isTrue);
        expect(h.added.calls, ['downloaded only true']);
      }),
    );
  });
}

void _handedOnTests() {
  group('the value of the filter', () {
    test(
      'the sections and See all of Recently added get the value of the chip',
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.commands
          ..pressDownloadedChip()
          ..pressRecentlyAdded();
        await h.shows((state) => state.isDownloadedOnly);
        h.commands
          ..pressDownloadedChip()
          ..pressRecentlyAdded();
        await h.shows((state) => !state.isDownloadedOnly);
        expect(h.destinations, const [
          OpenRecentlyAdded(downloadedOnly: true),
          OpenRecentlyAdded(),
        ]);
        const handed = ['downloaded only true', 'downloaded only false'];
        expect(h.added.calls, handed);
        expect(h.played.calls, handed);
        expect(h.suggested.calls, handed);
      }),
    );

    test(
      "Library's and Search's filters stay off while Home's is on",
      withoutShortWaits(() async {
        final h = await HomeHarness.create();
        h.container
          ..listen(libraryStateProvider, (_, _) {})
          ..listen(searchStateProvider, (_, _) {});
        h.commands.pressDownloadedChip();
        await h.shows((state) => state.isDownloadedOnly);
        await h.container.pump();
        expect(
          h.container.read(libraryStateProvider).isDownloadedOnly,
          isFalse,
        );
        expect(h.container.read(searchStateProvider).isDownloadedOnly, isFalse);
      }),
    );
  });
}
