// The list of the Manage library page and what it says of deletion.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/short_timers.dart';
import 'manage_library_harness.dart';

void main() {
  _rowTests();
  _statusTests();
  _availabilityTests();
}

void _rowTests() => group('the list', () {
  test(
    'has every track by title, with the size of its file on the server and '
    'never that of the download',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();

      final state = await h.open();

      expect(state.sort, LibrarySort.title);
      expect(
        [
          for (final row in state.rows)
            (row.id, row.row.title, row.serverBytes, row.row.length),
        ],
        const [
          ('d', 'Amber', 4000, Duration(seconds: 61)),
          ('c', 'Birch', null, Duration(milliseconds: 120500)),
          ('b', 'Cedar', 2000, null),
          ('a', 'Zither', 1000, Duration(seconds: 200)),
        ],
      );
    }),
  );

  test(
    'takes another order, but none that its menu does not have',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      final first = await h.open();
      expect(
        [for (final option in first.sorts) option.label],
        ['Title', 'Artist', 'Album', 'Year', 'Recently added'],
      );

      h.commands.chooseSort(LibrarySort.dateAdded);
      final added = await h.shows(
        (state) => state.titles.firstOrNull == 'Birch',
      );
      expect(added.titles, ['Birch', 'Zither', 'Cedar', 'Amber']);
      expect(added.sort, LibrarySort.dateAdded);

      h.commands.chooseSort(LibrarySort.recentlyPlayed);
      await h.container.pump();
      expect(h.state.sort, LibrarySort.dateAdded);
    }),
  );

  test(
    'is searched in its order, and whole again once the text is cleared',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      await h.open();

      h.commands.changeSearchText(' of zoe ');
      final found = await h.shows((state) => state.titles.length == 1);
      expect(found.searchText, 'of zoe');
      expect(found.titles, ['Amber']);

      h.commands.submitSearchText('quartz');
      final none = await h.shows((state) => state.status is EmptyStatus);
      expect(
        none.status,
        const EmptyStatus(message: 'No results for “quartz”.'),
      );

      h.commands.clearSearchText();
      final all = await h.shows((state) => state.titles.length == 4);
      expect(all.searchText, isEmpty);
    }),
  );

  test(
    'grows by a page, and keeps its rows after a failed one until it is read '
    'again',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create(hasMany: true);
      final first = await h.open();
      expect(
        (first.rows.length, first.moreStatus),
        (50, const LoadingStatus()),
      );

      h.reads.areListsFailing = true;
      h.commands.loadMore();
      final failed = await h.shows((state) => state.moreStatus is ErrorStatus);
      expect(failed.rows, hasLength(50));
      expect(
        failed.moreStatus,
        const ErrorStatus(
          message: "Couldn't load more of your library.",
          canRetry: true,
        ),
      );

      h.reads.areListsFailing = false;
      h.commands.pressTryAgain();
      await h.shows((state) => state.rows.length == 100);
      h.commands.loadMore();
      final all = await h.shows((state) => state.rows.length == 124);
      expect(all.moreStatus, const ReadyStatus());

      final reads = h.reads.listReads;
      h.commands.pressTryAgain();
      await h.container.pump();
      expect(h.reads.listReads, reads);
    }),
  );
});

void _statusTests() => group('without rows', () {
  test(
    'a library that never synced says so, but not during its first sync, and '
    'a search text finds no other words',
    withoutShortWaits(() async {
      const notSynced = EmptyStatus(
        message: 'Your library has not synced to this device yet.',
      );
      final h = await ManageLibraryHarness.create(
        isEmpty: true,
        hasSynced: false,
      );
      h.showPage();
      await h.shows((state) => state.status == notSynced);

      h.sync.set(const TrackSyncState(library: SyncingLine()));
      await h.shows((state) => state.status is LoadingStatus);
      h.sync.set(const TrackSyncState());
      await h.shows((state) => state.status == notSynced);

      h.commands.submitSearchText('amber');
      await h.shows(
        (state) => state.searchText == 'amber' && state.status == notSynced,
      );
    }),
  );

  test(
    'a synced library without tracks is empty',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create(isEmpty: true);
      h.showPage();
      final state = await h.shows((state) => state.status is! LoadingStatus);
      expect(state.status, const EmptyStatus());
    }),
  );

  test(
    'a library that cannot be read says so until it can',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create();
      h.reads.areListsFailing = true;
      h.showPage();
      final failed = await h.shows((state) => state.status is ErrorStatus);
      expect(
        failed.status,
        const ErrorStatus(
          message: "Couldn't load your library.",
          canRetry: true,
        ),
      );

      h.reads.areListsFailing = false;
      h.commands.pressTryAgain();
      expect((await h.shows((state) => state.rows.isNotEmpty)).rows.length, 4);
    }),
  );
});

typedef _Server = ({
  FutureOr<AppInfo> info,
  bool isOffline,
  ServerBlockedReason blocked,
});

typedef _Says = ({String text, bool canReview, bool canCheckAgain});

_Server _server(
  FutureOr<AppInfo> info, {
  bool isOffline = false,
  ServerBlockedReason blocked = ServerBlockedReason.none,
}) => (info: info, isOffline: isOffline, blocked: blocked);

const _unreachable =
    "Can't reach the server right now. Server deletion needs a connection.";

final _table = <String, (_Server, _Says)>{
  'being checked': (
    _server(Completer<AppInfo>().future),
    (
      text: 'Checking what this server allows…',
      canReview: false,
      canCheckAgain: false,
    ),
  ),
  'not offered': (
    _server(const AppInfo()),
    (
      text: "This server doesn't support deleting tracks.",
      canReview: false,
      canCheckAgain: true,
    ),
  ),
  'turned off': (
    _server(serverInfo(serverDelete: false)),
    (
      text: 'Server deletion is turned off on this server.',
      canReview: false,
      canCheckAgain: true,
    ),
  ),
  'turned off, offline': (
    _server(serverInfo(serverDelete: false), isOffline: true),
    (
      text: 'Server deletion is turned off on this server.',
      canReview: false,
      canCheckAgain: false,
    ),
  ),
  'known only from before': (
    _server(serverInfo().asCached()),
    (text: _unreachable, canReview: false, canCheckAgain: true),
  ),
  'not known at all': (
    _server(const AppInfo().asBuiltInDefault()),
    (text: _unreachable, canReview: false, canCheckAgain: true),
  ),
  'offline': (
    _server(serverInfo(), isOffline: true),
    (text: _unreachable, canReview: false, canCheckAgain: false),
  ),
  'ready': (
    _server(serverInfo()),
    (
      text:
          'Server deletion is enabled on this server. Deleting removes music '
          'from the server permanently.',
      canReview: true,
      canCheckAgain: false,
    ),
  ),
  'another server': (
    _server(serverInfo(), blocked: ServerBlockedReason.differentServer),
    (
      text:
          'Server deletion is not available: a different server answers at '
          'this address.',
      canReview: false,
      canCheckAgain: false,
    ),
  ),
  'signed out, known only from before': (
    _server(serverInfo().asCached(), blocked: ServerBlockedReason.signedOut),
    (
      text: 'Server deletion is not available: you are signed out.',
      canReview: false,
      canCheckAgain: false,
    ),
  ),
};

void _availabilityTests() => group('deletion', () {
  for (final MapEntry(key: name, value: (server, says)) in _table.entries) {
    test(
      '$name: its sentence, and what can be pressed',
      withoutShortWaits(() async {
        final h = await ManageLibraryHarness.create(info: server.info);
        h.blocked = server.blocked;
        if (server.isOffline) h.goOffline();
        await h.open();
        final unpicked = await h.shows(
          (state) => state.deletionText == says.text,
        );
        expect(unpicked.canReviewDeletion, isFalse);
        expect(unpicked.canCheckAgain, says.canCheckAgain);
        h.commands.pressReviewDeletion();
        expect(h.destinations, isEmpty);

        h.pick(['b']);
        expect(
          (await h.shows((state) => state.pickedCount == 1)).canReviewDeletion,
          says.canReview,
        );
        h.commands.pressReviewDeletion();
        expect(
          h.destinations.whereType<OpenDeletionReview>(),
          hasLength(says.canReview ? 1 : 0),
        );
        h.commands.pressDeletions();
        expect(h.destinations.last, const OpenDeletionJobs());

        final reads = h.infoReads;
        h.commands.pressCheckAgain();
        await h.container.pump();
        expect(h.infoReads - reads, says.canCheckAgain ? 1 : 0);
      }),
    );
  }

  test(
    'says that it is checking while the server is asked again, and asks it '
    'only once',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create(
        info: serverInfo(serverDelete: false).asCached(),
      );
      await h.open();
      await h.shows((state) => state.canCheckAgain);

      final answer = Completer<AppInfo>();
      h.info = answer.future;
      final reads = h.infoReads;
      h.commands.pressCheckAgain();
      final checking = await h.shows((state) => !state.canCheckAgain);
      expect(checking.deletionText, 'Checking what this server allows…');
      h.commands.pressCheckAgain();
      await h.container.pump();
      expect(h.infoReads - reads, 1);

      answer.complete(serverInfo().asCached());
      final after = await h.shows((state) => state.canCheckAgain);
      expect(after.deletionText, _unreachable);
    }),
  );

  test(
    'is ready once the server, asked again, answers that it is',
    withoutShortWaits(() async {
      final h = await ManageLibraryHarness.create(
        info: serverInfo().asCached(),
      );
      await h.open();
      h.pick(['b']);
      await h.shows((state) => state.canCheckAgain && state.pickedCount == 1);

      h.info = serverInfo();
      h.commands.pressCheckAgain();

      final ready = await h.shows((state) => state.canReviewDeletion);
      expect(ready.canCheckAgain, isFalse);
    }),
  );
});
