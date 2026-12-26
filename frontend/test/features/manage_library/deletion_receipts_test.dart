// The pages of receipts: more of them, a failure, the connection.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/deletion_history_text.dart';
import 'package:frontend/services/session_service.dart';

import 'deletions_harness.dart';

/// The receipts r5 to r1, the newest first, two to a page.
Future<DeletionsHarness> _fiveReceipts({bool isVerified = true}) async {
  final h = await DeletionsHarness.create(isVerified: isVerified);
  for (var i = 1; i <= 5; i++) {
    h.serverHas('r$i', 'succeeded', createdAt: i);
  }
  return h..pageSize = 2;
}

void _moreTests() => group('more receipts', () {
  test('Load more is ignored while a page is being read', () async {
    final h = await _fiveReceipts();
    final first = await h.showsPage();
    expect(first.second, ['r5', 'r4']);
    expect(first.hasMore, isTrue);
    final gate = Completer<void>();
    h.historyGate = gate.future;

    h.commands
      ..loadMore()
      ..loadMore();
    expect(h.state.moreStatus, const LoadingStatus());
    h.commands.loadMore();
    gate.complete();
    expect((await h.showsRead()).second, ['r5', 'r4', 'r3', 'r2']);
    h.commands.loadMore();
    final all = await h.showsRead();

    expect(all.second, ['r5', 'r4', 'r3', 'r2', 'r1']);
    expect(all.hasMore, isFalse);
    h.commands.loadMore();
    expect(h.historyReads, [null, 'r4', 'r2']);
  });

  test('a further page that failed keeps the rows, and Try again asks for that '
      'page', () async {
    final h = await _fiveReceipts();
    await h.showsPage();
    h.historyError = apiError(500, 'server_error', retryable: false);
    h.commands.loadMore();
    final failed = await h.showsRead();

    expect(failed.status, const ReadyStatus());
    expect(failed.second, ['r5', 'r4']);
    expect(
      failed.moreStatus,
      const ErrorStatus(message: moreDeletionHistoryFailedText, canRetry: true),
    );
    h.historyError = null;
    h.commands.loadMore();
    expect(h.historyReads, [null, 'r4']);
    h.commands.pressTryAgain();

    expect((await h.showsRead()).second, ['r5', 'r4', 'r3', 'r2']);
    expect(h.historyReads, [null, 'r4', 'r4']);
  });

  test('a deletion that finishes joins the receipts above all the pages that '
      'are loaded, and paging goes on after them', () async {
    final h = await _fiveReceipts();
    final id = await h.delete(['a']);
    await h.showsPage();
    h.commands.loadMore();
    await h.showsRead();

    h.serverEnds(id, 'succeeded', itemStatus: 'deleted');
    await h.poll();
    final joined = await h.shows((state) => state.second.contains(id));
    // The running one took a place on the first page.
    expect(joined.second, [id, 'r5', 'r4', 'r3']);
    h.commands.loadMore();
    final next = await h.showsRead();

    expect(next.second, [id, 'r5', 'r4', 'r3', 'r2', 'r1']);
  });

  test('where a whole page of new receipts came between, the list starts '
      'again at them and leaves none out', () async {
    final h = await _fiveReceipts();
    await h.showsPage();
    for (var i = 6; i <= 8; i++) {
      h.serverHas('r$i', 'succeeded', createdAt: i);
    }

    h.openPage();
    final renewed = await h.shows((state) => state.second.contains('r8'));

    expect(renewed.second, ['r8', 'r7']);
    h.commands.loadMore();
    expect((await h.showsRead()).second, ['r8', 'r7', 'r6', 'r5']);
  });
});

void _closedTests() => group('a page that was closed', () {
  test('drops the answer it was waiting for, which the next visit does not '
      'show', () async {
    final h = await DeletionsHarness.create();
    h.serverHas('before', 'succeeded', createdAt: 5);
    final gate = Completer<void>();
    h
      ..historyGate = gate.future
      ..openPage();
    await h.historyAsked(1);

    await h.closePage();
    h.api.serverJobs.clear();
    h.serverHas('after', 'succeeded', createdAt: 9);
    h.states.clear();
    h.historyGate = null;
    h.openPage();
    gate.complete();
    final state = await h.showsRead();

    expect(state.second, ['after']);
    expect(h.states.expand((state) => state.second), isNot(contains('before')));
  });
});

void _connectionTests() => group('a list that could not be read', () {
  test('a list that could not be asked for is read when the server is '
      'verified', () async {
    final h = await _fiveReceipts(isVerified: false);
    final failed = await h.showsPage();
    expect(
      failed.status,
      const ErrorStatus(message: needsConnectionText, canRetry: true),
    );
    expect(h.historyReads, isEmpty);

    await h.deletions.verify();

    final state = await h.shows((state) => state.receipts.isNotEmpty);
    expect(state.second, ['r5', 'r4']);
  });

  test('offline nothing is asked, and the page is read when the app is online '
      'again', () async {
    final h = await _fiveReceipts();
    h
      ..goOffline()
      ..openPage();
    expect(
      h.state.status,
      const ErrorStatus(message: needsConnectionText, canRetry: true),
    );
    expect(h.historyReads, isEmpty);

    h.goOnline();

    final state = await h.shows((state) => state.receipts.isNotEmpty);
    expect(state.second, ['r5', 'r4']);
  });

  test('a further page that the network dropped is read when the app is online '
      'again', () async {
    final h = await _fiveReceipts();
    await h.showsPage();
    h.historyError = NetworkException('down', attemptsMade: 1);
    h.commands.loadMore();
    final failed = await h.showsRead();
    expect(
      failed.moreStatus,
      const ErrorStatus(message: needsConnectionText, canRetry: true),
    );
    h.goOffline();
    h.historyError = null;

    h.goOnline();

    final state = await h.shows((state) => state.receipts.length == 4);
    expect(state.second, ['r5', 'r4', 'r3', 'r2']);
  });

  for (final (blocked, message) in [
    (
      ServerBlockedReason.differentServer,
      'Deletion history is not available: a different server answers at this '
          'address.',
    ),
    (
      ServerBlockedReason.signedOut,
      'Deletion history is not available: you are signed out.',
    ),
  ]) {
    test('Try again is not offered where it cannot help: '
        '${blocked.name}', () async {
      final h = await _fiveReceipts();
      h
        ..blocked = blocked
        ..goOffline()
        ..openPage();
      expect(h.state.status, ErrorStatus(message: message, canRetry: false));
    });
  }

  test('a failure other than the connection says so, and Try again reads the '
      'list', () async {
    final h = await _fiveReceipts();
    h.historyError = apiError(500, 'server_error', retryable: false);
    final failed = await h.showsPage();
    expect(
      failed.status,
      const ErrorStatus(message: deletionHistoryFailedText, canRetry: true),
    );

    h.historyError = null;
    h.commands.pressTryAgain();

    expect((await h.showsRead()).second, ['r5', 'r4']);
  });
});

void _finishedTests() => group('a deletion that finished', () {
  test('while the receipts cannot be read is not under way, beside one that '
      'is', () async {
    final h = await DeletionsHarness.create();
    h.historyError = NetworkException('down', attemptsMade: 1);
    final over = await h.delete(['a']);
    final running = await h.delete(['b']);
    await h.showsPage();

    h.serverEnds(over, 'succeeded', itemStatus: 'deleted');
    await h.poll();

    final state = await h.shows(
      (state) => state.unfinished.any((row) => row.statusText == 'Deleted'),
    );
    expect(state.receipts, isEmpty);
    expect(state.row(over).isUnderWay, isFalse);
    expect(state.row(over).needsAttention, isFalse);
    expect(state.row(running).isUnderWay, isTrue);
  });
});

void main() {
  _finishedTests();
  _moreTests();
  _connectionTests();
  _closedTests();
}
