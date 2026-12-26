// The tracks of an open deletion, and the names on the rows of the receipts.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/deletion_history_text.dart';
import 'package:frontend/services/session_service.dart';

import '../../helpers/fake_library_tools_api.dart';
import '../../helpers/run_async_until.dart';
import 'deletions_harness.dart';

/// The page with one receipt, 'old', of a track that was deleted and one that
/// was not.
Future<DeletionsHarness> _oneReceipt() async {
  final h = await DeletionsHarness.create();
  h.serverHas(
    'old',
    'partial',
    createdAt: 100,
    tracks: {'Ember': 'deleted', 'Fern': 'conflict'},
  );
  await h.showsPage();
  return h;
}

void _openTests() => group('an open deletion', () {
  test('an opened receipt lists what became of each track, and stays a receipt '
      'only', () async {
    final h = await _oneReceipt();

    h.commands.openReceipt('old');
    expect(h.state.row('old').details!.status, const LoadingStatus());
    final state = await h.shows(
      (state) => state.row('old').details?.status == const ReadyStatus(),
    );

    expect(outcomesOf(state.row('old')), [
      ('Ember', 'Deleted'),
      ('Fern', 'Not deleted: the track changed after you selected it'),
    ]);
    expect(
      [for (final t in state.row('old').details!.tracks) t.wasNotDeleted],
      [false, true],
    );
    expect(h.states.expand((state) => state.unfinished), isEmpty);
    expect(h.historyReads, [null]);
    h.commands.closeDetails('old');
    expect(h.state.row('old').details, isNull);
  });

  test(
    'a track that was kept because its other copy does not stay says so',
    () async {
      final h = await DeletionsHarness.create();
      h.api.serverJobs['old'] =
          deletionJobJson('old', status: 'failed', createdAt: 100, [
            deletionItemJson(
              'a',
              status: 'failed',
              error: 'other_copy_gone',
              title: 'Amber',
            ),
          ]);
      await h.showsPage();

      h.commands.openReceipt('old');
      final state = await h.shows(
        (state) => state.row('old').details?.status == const ReadyStatus(),
      );

      expect(outcomesOf(state.row('old')), [
        (
          'Amber',
          'Not deleted: the other copy is gone or is being deleted, so this one '
              'was kept',
        ),
      ]);
    },
  );

  test('an opened deletion of the first part lists its tracks, and stays open '
      'as a receipt', () async {
    final h = await DeletionsHarness.create();
    final id = await h.delete(['b', 'a']);
    await h.showsPage();

    h.commands.openUnfinished(id);
    final open = await h.shows(
      (state) => state.row(id).details?.tracks.first.title != null,
    );
    expect(outcomesOf(open.row(id)), [
      ('Birch', 'Waiting to be deleted'),
      ('Amber', 'Waiting to be deleted'),
    ]);
    expect(
      [for (final track in open.row(id).details!.tracks) track.wasNotDeleted],
      [false, false],
    );

    h.serverEnds(id, 'failed', itemStatus: 'busy');
    await h.poll();
    final ended = await h.shows((state) => state.receipts.isNotEmpty);
    expect(outcomesOf(ended.row(id)), [
      ('Birch', 'Not deleted: the server was working on it'),
      ('Amber', 'Not deleted: the server was working on it'),
    ]);
  });
});

void _failedTitleTests() => group('titles that the library could not give', () {
  test('stay open and are asked for again the next time the page has '
      'something new', () async {
    final h = await DeletionsHarness.create();
    final id = await h.delete(['b', 'a']);
    h.reads.areTracksByIdFailing = true;
    await h.showsPage();
    h.commands.openUnfinished(id);
    await h.container.pump();
    final failed = h.reads.tracksByIdReads.length;
    await h.container.pump();
    expect(h.reads.tracksByIdReads, hasLength(failed));
    List<String?> titles() => [
      for (final (title, _) in outcomesOf(h.state.row(id))) title,
    ];
    expect(titles(), [null, null]);

    h.reads.areTracksByIdFailing = false;
    h.commands
      ..closeDetails(id)
      ..openUnfinished(id);
    await h.shows((state) => state.row(id).details?.tracks.first.title != null);
    expect(titles(), ['Birch', 'Amber']);
  });
});

void _unreadableTests() => group(
  'a receipt whose tracks could not be read',
  () {
    test(
      'a receipt whose tracks the server could not give says so, and Try again '
      'reads them',
      () async {
        final h = await _oneReceipt();
        final give = h.api.onGetJob;
        h.api.onGetJob = (_) async =>
            throw apiError(500, 'server_error', retryable: false);
        h.commands.openReceipt('old');
        final failed = await h.shows(
          (state) => state.row('old').details?.status is ErrorStatus,
        );
        expect(
          failed.row('old').details!.status,
          const ErrorStatus(message: deletionTracksFailedText, canRetry: true),
        );

        h.api.onGetJob = give;
        h.commands.pressDetailsTryAgain('old');
        expect(h.state.row('old').details!.status, const LoadingStatus());

        final read = await h.shows(
          (state) => state.row('old').details?.status == const ReadyStatus(),
        );
        expect(outcomesOf(read.row('old')), hasLength(2));
      },
    );

    test(
      'a receipt opened offline says that it needs a connection, and shows its '
      'tracks when that is back',
      () async {
        final h = await _oneReceipt();
        h.goOffline();

        h.commands.openReceipt('old');
        expect(
          h.state.row('old').details!.status,
          const ErrorStatus(message: needsConnectionText, canRetry: true),
        );
        await h.deletions.settlePass();
        h.goOnline();
        h.deletions.manager.request('networkRecovered', bypassBackoff: true);

        await h.shows(
          (state) => state.row('old').details?.status == const ReadyStatus(),
        );
      },
    );

    test('each receipt opened while the server is not verified says so, also '
        'behind one that waits already', () async {
      final h = await _oneReceipt();
      h.serverHas('older', 'failed', createdAt: 50);
      h.openPage();
      await h.shows((state) => state.receipts.length == 2);
      h.deletions.gate.gate.stop();

      h.commands.openReceipt('old');
      await turnsUntil(
        () => h.state.row('old').details!.status is ErrorStatus,
        reason: 'the first one says so',
      );
      h.commands.openReceipt('older');

      for (final id in ['old', 'older']) {
        expect(
          h.state.row(id).details!.status,
          const ErrorStatus(message: needsConnectionText, canRetry: true),
        );
      }
    });

    test('a receipt opened while the app does not know what the server offers '
        'says that it needs a connection', () async {
      final h = await _oneReceipt();
      h.deletions.feature = null;

      h.commands.openReceipt('old');

      final state = await h.shows(
        (state) => state.row('old').details?.status is ErrorStatus,
      );
      expect(
        state.row('old').details!.status,
        const ErrorStatus(message: needsConnectionText, canRetry: true),
      );
    });

    test('a receipt opened after the sign-in ended says why and offers no Try '
        'again', () async {
      final h = await _oneReceipt();
      h
        ..goOffline()
        ..blocked = ServerBlockedReason.signedOut;

      h.commands.openReceipt('old');

      expect(
        h.state.row('old').details!.status,
        const ErrorStatus(
          message: 'Deletion history is not available: you are signed out.',
          canRetry: false,
        ),
      );
    });
  },
);

void _namesTests() => group('the names on a receipt', () {
  test('the names of a receipt are read once, when its row is first on '
      'screen', () async {
    final h = await _oneReceipt();
    h.serverHas('below', 'succeeded', createdAt: 50);
    final reads = h.api.callsOf('getJob');
    expect(reads, isEmpty);

    final row = h.container.listen(receiptNamesProvider('old'), (_, _) {});
    expect(row.read(), isNull);
    await turnsUntil(() => row.read() != null, reason: 'the names are read');
    expect(row.read(), 'Ember, Fern');
    row.close();
    await h.container.pump();
    final again = h.container.listen(receiptNamesProvider('old'), (_, _) {});

    expect(again.read(), 'Ember, Fern');
    expect(h.api.callsOf('getJob'), ['getJob old']);
    expect(h.deletions.manager.jobs.value, isEmpty);
  });

  test('names that could not be read leave the row as it is, and are not asked '
      'for again', () async {
    final h = await _oneReceipt();
    final before = h.state;
    final asked = Completer<void>();
    h.api.onGetJob = (_) async {
      asked.complete();
      throw apiError(500, 'server_error', retryable: false);
    };
    final row = h.container.listen(receiptNamesProvider('old'), (_, _) {});
    await asked.future;
    row.close();
    await h.container.pump();
    final again = h.container.listen(receiptNamesProvider('old'), (_, _) {});
    await h.container.pump();

    expect(again.read(), isNull);
    expect(h.state, before);
    expect(h.api.callsOf('getJob'), ['getJob old']);
  });

  test('names that the network dropped are asked for again once the app is '
      'online again', () async {
    final h = await _oneReceipt();
    final give = h.api.onGetJob;
    h.api.onGetJob = (_) async =>
        throw NetworkException('down', attemptsMade: 1);
    final row = h.container.listen(receiptNamesProvider('old'), (_, _) {});
    await turnsUntil(
      () => h.api.callsOf('getJob').isNotEmpty,
      reason: 'the names are asked for',
    );
    await h.container.pump();
    h.goOffline();
    await h.container.pump();
    expect(h.api.callsOf('getJob'), hasLength(1));
    h.api.onGetJob = give;

    h.goOnline();

    await turnsUntil(() => row.read() != null, reason: 'the names are read');
    expect(row.read(), 'Ember, Fern');
    expect(h.api.callsOf('getJob'), hasLength(2));
  });

  test(
    'a receipt whose names were read lists its tracks offline too',
    () async {
      final h = await _oneReceipt();
      final row = h.container.listen(receiptNamesProvider('old'), (_, _) {});
      await turnsUntil(() => row.read() != null, reason: 'the names are read');
      h
        ..goOffline()
        ..commands.openReceipt('old');

      final opened = h.state.row('old');
      expect(opened.details!.status, const ReadyStatus());
      expect(outcomesOf(opened), hasLength(2));
    },
  );

  test('closing the page ends a read of names that still waits', () async {
    final h = await _oneReceipt();
    h.api.onGetJob = (_) => Completer<Never>().future;
    final row = h.container.listen(receiptNamesProvider('old'), (_, _) {});
    row.close();

    await h.closePage();

    expect(h.container.exists(receiptNamesProvider('old')), isFalse);
  });
});

void main() {
  _openTests();
  _failedTitleTests();
  _unreadableTests();
  _namesTests();
}
