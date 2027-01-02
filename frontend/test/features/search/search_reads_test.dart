import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'search_harness.dart';

const _loadFailed = ErrorStatus(
  message: "Couldn't load your library.",
  canRetry: true,
);
const _rowsFailed = ErrorStatus(
  message: "Couldn't load more of your library.",
  canRetry: true,
);

void main() {
  _textTests();
  _lateAnswerTests();
  _failureTests();
  _filterTests();
  _liveTests();
  _refreshTests();
  _unstartedSyncTests();
  _lifetimeTests();
}

void _textTests() {
  test(
    'typed text counts once the typing pauses, without the spaces around it, '
    'and a cleared one gives the page without a search at once',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      expect(h.listen().sections, isEmpty);
      expect(h.state.status, const ReadyStatus());
      expect(h.reads.listReads, 0);
      h.commands
        ..changeSearchText('b')
        ..changeSearchText(' bo ');
      expect(h.state.searchText, '');
      final found = await h.shows((state) => state.isRead);
      expect(found.names(MediaKind.artists), ['Bo']);
      expect({for (final state in h.states) state.searchText}, {'', 'bo'});

      h.commands.clearSearchText();
      expect(h.state.searchText, '');
      expect(h.state.sections, isEmpty);
      expect(h.state.status, const ReadyStatus());
    }),
  );
}

void _lateAnswerTests() {
  for (final (name, next, tracks) in <(String, String, List<String>?)>[
    ('an older text is dropped when it comes last', 'glow', ['Glow']),
    ('a text that was cleared changes nothing', '', null),
  ]) {
    test(
      'an answer for $name',
      withoutShortWaits(() async {
        final h = await SearchHarness.create();
        final late = Completer<void>();
        h.reads.listGate = late.future;
        h.listen();
        h.commands.submitSearchText('moth');
        await h.shows((state) => state.status is LoadingStatus);
        await turnsUntil(() => h.reads.listReads == 4, reason: 'the reads');

        h.reads.listGate = null;
        h.commands.submitSearchText(next);
        await h.shows(
          (state) => state.searchText == next && (next.isEmpty || state.isRead),
        );
        h.states.clear();
        late.complete();
        await turnsUntil(
          () => h.reads.openLists == (next.isEmpty ? 0 : 4),
          reason: 'the end of the older reads',
        );
        await h.container.pump();
        for (final state in [...h.states, h.state]) {
          expect(state.searchText, next);
          expect(state.names(MediaKind.tracks), tracks);
          expect(state.status, const ReadyStatus());
        }
      }),
    );
  }
}

void _failureTests() {
  test(
    'a failed read of the shown text keeps its rows and tells of it, and a '
    'retry reads that text again',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      final before = await h.search('moth');
      expect(before.moreStatus, const ReadyStatus());
      h.reads.areListsFailing = true;
      await h.retitle('m2', 'Dusk');
      final failed = await h.shows((state) => state.moreStatus == _rowsFailed);
      expect(failed.status, const ReadyStatus());
      expect(failed.sections, before.sections);

      h.reads.areListsFailing = false;
      h.states.clear();
      h.commands.retry();
      final again = await h.shows(
        (state) => state.names(MediaKind.tracks)!.contains('Dusk'),
      );
      expect(again.searchText, 'moth');
      expect([
        for (final state in h.states) state.names(MediaKind.artists),
      ], everyElement(['Moth Choir']));
      await h.shows((state) => state.moreStatus == const ReadyStatus());
    }),
  );

  test(
    'a text that cannot be read says so without the rows of the one before, '
    'and a retry reads the text shown now',
    withoutShortWaits(() async {
      final h = await SearchHarness.create(onDevice: const {});
      await h.search('moth');
      h.reads.areListsFailing = true;
      h.commands.submitSearchText('glow');
      final failed = await h.shows((state) => state.status == _loadFailed);
      expect(failed.names(MediaKind.tracks), isEmpty);

      h.commands.submitSearchText('bo');
      await h.shows(
        (state) => state.searchText == 'bo' && state.status == _loadFailed,
      );
      h.reads.areListsFailing = false;
      h.commands.retry();
      final state = await h.shows((state) => state.isRead);
      expect(state.searchText, 'bo');
      expect(state.names(MediaKind.artists), ['Bo']);
    }),
  );
}

void _filterTests() {
  test(
    'offline turns the filter on and it can be turned off there; back online '
    'only one that offline turned on goes off',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('moth');
      Future<void> filterIs(bool isOn) async {
        await h.container.pump();
        final state = await h.shows((state) => state.isRead);
        expect(state.isDownloadedOnly, isOn);
        expect(state.section(MediaKind.tracks).count, isOn ? 1 : 4);
      }

      h.goOffline();
      await filterIs(true);
      h.goOnline();
      await filterIs(false);
      h.goOffline();
      await filterIs(true);
      h.commands.pressDownloaded();
      await filterIs(false);
      h.commands.pressDownloaded();
      await filterIs(true);
      h.goOnline();
      await filterIs(true);
    }),
  );
}

void _liveTests() {
  test(
    'with the filter on, a download that ends and one that is deleted change '
    'the rows and the numbers',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('moth');
      h.commands.pressDownloaded();
      Future<void> shows(Map<MediaKind, List<String>> names) async {
        final state = await h.shows(
          (state) =>
              state.isRead &&
              names.entries.every(
                (kind) =>
                    state.names(kind.key)!.join('|') == kind.value.join('|') &&
                    state.section(kind.key).count == kind.value.length,
              ),
        );
        expect(state.isDownloadedOnly, isTrue);
      }

      await shows(const {
        MediaKind.artists: [],
        MediaKind.albums: ['Moth'],
        MediaKind.singles: [],
        MediaKind.tracks: ['Moth Light'],
      });
      await h.finishDownload('s1');
      await h.finishDownload('a1');
      await shows(const {
        MediaKind.artists: ['Moth Choir'],
        MediaKind.albums: ['Moth', 'Air'],
        MediaKind.singles: ['Little Moth'],
        MediaKind.tracks: ['Moth Light', 'Little Moth', 'Fog'],
      });
      await h.removeDownload('m1');
      await shows(const {
        MediaKind.artists: ['Moth Choir'],
        MediaKind.albums: ['Air'],
        MediaKind.singles: ['Little Moth'],
        MediaKind.tracks: ['Little Moth', 'Fog'],
      });
    }),
  );
}

void _refreshTests() {
  test(
    'Refresh syncs once however often it is pressed, and then reads the text '
    'shown by then again',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('bo');
      unawaited(h.commands.pressRefresh());
      unawaited(h.commands.pressRefresh());
      await h.container.pump();
      expect(h.sync.userSyncs, hasLength(1));
      await h.search('moth');
      final reads = h.reads.listReads;

      h.sync.userSyncs.single.complete(const NoSyncLine());
      await turnsUntil(() => h.reads.listReads > reads, reason: 'a read');
      final state = await h.shows((state) => state.isRead);
      expect(h.reads.listReads, reads + 4);
      expect(state.searchText, 'moth');

      unawaited(h.commands.pressRefresh());
      expect(h.sync.userSyncs, hasLength(2));
    }),
  );

  test(
    'a sync that fails keeps the rows, with its line beside them; offline '
    'there is no refresh',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      final before = await h.search('moth');
      expect(before.canRefresh, isTrue);
      h.states.clear();
      for (final end in <void Function(Completer<SyncLine?>)>[
        (sync) => sync.complete(const SyncFailedLine()),
        (sync) => sync.completeError(StateError('')),
      ]) {
        final reads = h.reads.listReads;
        unawaited(h.commands.pressRefresh());
        h.sync.set(const TrackSyncState(library: SyncFailedLine()));
        end(h.sync.userSyncs.last);
        await turnsUntil(
          () => h.reads.listReads == reads + 4,
          reason: 'the reads',
        );
        await h.shows((state) => state.syncLine == const SyncFailedLine());
      }
      for (final state in h.states) {
        expect(state.sections, before.sections);
        expect(state.status, const ReadyStatus());
      }

      h.goOffline();
      expect(
        (await h.shows((state) => !state.canRefresh)).syncLine,
        const NoSyncLine(),
      );
      unawaited(h.commands.pressRefresh());
      expect(h.sync.userSyncs, hasLength(2));

      h.commands.pressSettings();
      expect(h.destinations, const [OpenSettings()]);
    }),
  );
}

void _unstartedSyncTests() {
  test(
    'a refresh that no sync came of says so, but not when the device is '
    'offline by then',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('moth');
      unawaited(h.commands.pressRefresh());
      h.sync.userSyncs.last.complete(null);
      await turnsUntil(() => h.toasts.isNotEmpty, reason: 'the message');
      expect(h.toasts, ["Couldn't sync your library."]);

      unawaited(h.commands.pressRefresh());
      final reads = h.reads.listReads;
      h.goOffline();
      h.sync.userSyncs.last.complete(null);
      await turnsUntil(() => h.reads.listReads > reads, reason: 'a read');
      await h.container.pump();
      expect(h.toasts, hasLength(1));
    }),
  );
}

void _lifetimeTests() {
  test(
    'after another tab of the app the text, the filter and the rows are as '
    'before, and everything ends with the session',
    withoutShortWaits(() async {
      final h = await SearchHarness.create();
      await h.search('moth');
      h.commands.pressDownloaded();
      final before = await h.shows(
        (state) => state.isDownloadedOnly && state.isRead,
      );
      final navigation = h.container.read(navigationCommandsProvider)
        ..selectTab(ShellTab.home);
      h.leave();
      await h.container.pump();
      navigation.selectTab(ShellTab.search);
      expect(h.listen(), before);
      await h.container.pump();
      expect(h.state, before);
      expect(before.names(MediaKind.tracks), ['Moth Light']);

      h.container.dispose();
      await turnsUntil(() => h.reads.openLists == 0, reason: 'the last watch');
    }),
  );
}
