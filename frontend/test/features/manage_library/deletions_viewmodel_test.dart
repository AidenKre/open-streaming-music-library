// Which part of the Deletions page a deletion stands in.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/deletion_history_text.dart';
import 'package:frontend/models/track_names.dart';

import 'deletions_harness.dart';

void _firstPartTests() => group('the first part', () {
  test('a refused deletion and one the server does not know any more are in '
      'the first part, each with its reason', () async {
    final h = await DeletionsHarness.create();
    final forgotten = await h.delete(['a', 'b']);
    h.api.serverJobs.remove(forgotten);
    await h.poll();
    h.api.onCreateJob = (_) async =>
        throw apiError(409, 'track_pending_deletion', retryable: false);
    final refused = await h.delete(['b']);

    final state = await h.showsPage();

    expect(state.receipts, isEmpty);
    expect(state.first, [refused, forgotten]);
    final [refusedRow, forgottenRow] = state.notInReceipts;
    expect(refusedRow.statusText, 'The server refused the request');
    expect(
      refusedRow.reason,
      'A track in this request is already being deleted. Nothing was deleted.',
    );
    expect(refusedRow.countText, '1 track');
    expect(forgottenRow.statusText, 'Status unknown');
    expect(forgottenRow.reason, deletionResultUnknownText);
    expect(forgottenRow.countText, '2 tracks');
    expect([refusedRow, forgottenRow].map((row) => row.needsAttention), [
      true,
      true,
    ]);
  });

  test('a running deletion is in the first part alone, with the names this '
      'device has of its tracks', () async {
    final h = await DeletionsHarness.create();
    final running = await h.delete(['b', 'a']);
    h.serverHas('old', 'succeeded', createdAt: 100);

    h.openPage();
    final state = await h.shows(
      (state) =>
          state.receipts.isNotEmpty && state.notInReceipts[0].namesText != null,
    );

    expect(state.first, [running]);
    expect(state.second, ['old']);
    final row = state.notInReceipts.single;
    expect(row.namesText, 'Birch, Amber');
    expect(row.reason, isNull);
    expect(row.dateText, '2 Dec 2026, 5:12 PM');
    expect(row.needsAttention, isFalse);
  });

  test('a deletion still being sent is above the newer ones the server '
      'has', () async {
    final h = await DeletionsHarness.create();
    final answer = Completer<Never>();
    h.api.onCreateJob = (_) => answer.future;
    final sending = await h.deletions.submitAll([('a', 1)]);
    h.serverHas('left', 'running', createdAt: decemberSecond + 5);
    h.serverHas('right', 'running', createdAt: decemberSecond + 9);

    h.openPage();
    final state = await h.shows((state) => state.notInReceipts.length == 3);

    expect(state.first, [sending, 'right', 'left']);
    expect(state.notInReceipts.first.statusText, 'Sending to the server');
  });

  test('a running deletion below the receipts loaded, which could not be asked '
      'for with the page, is asked for with the next first page', () async {
    final h = await DeletionsHarness.create();
    h.pageSize = 1;
    h.serverHas('elsewhere', 'running', createdAt: 100);
    final id = await h.delete(['a']);
    final list = h.api.onListUnfinished;
    h.api.onListUnfinished = (_, _) async =>
        throw apiError(500, 'server_error', retryable: false);
    expect((await h.showsPage()).first, [id]);
    h.api.onListUnfinished = list;

    h.serverEnds(id, 'succeeded', itemStatus: 'deleted');
    await h.poll();

    final state = await h.shows((state) => state.first.contains('elsewhere'));
    expect(state.first, isNot(contains(id)));
    expect(state.second, [id]);
  });

  test('a deletion started on another device is loaded with the page, and '
      'asked for again once the connection is back', () async {
    final h = await DeletionsHarness.create();
    h.serverHas(
      'elsewhere',
      'running',
      createdAt: decemberSecond,
      tracks: {'Cedar': 'deleted', 'Dune': 'running'},
    );
    h.goOffline();
    h.openPage();
    expect(h.state.notInReceipts, isEmpty);

    h.goOnline();
    final state = await h.shows((state) => state.notInReceipts.isNotEmpty);

    expect(state.first, ['elsewhere']);
    expect(state.notInReceipts.single.namesText, 'Cedar, Dune');
    expect((await h.showsRead()).second, isEmpty);
  });
});

void _elsewhereTests() => group('deletions of another device', () {
  test('a deletion that another device starts while the page is open is in the '
      'first part when the first page is read again', () async {
    final h = await DeletionsHarness.create();
    final id = await h.delete(['a']);
    await h.showsPage();
    h.serverHas('elsewhere', 'running', createdAt: decemberSecond + 90);

    h.serverEnds(id, 'succeeded', itemStatus: 'deleted');
    await h.poll();

    final state = await h.shows((state) => state.first.contains('elsewhere'));
    expect(state.first, ['elsewhere']);
    expect(state.second, [id]);
    expect((await h.showsRead()).moreStatus, const ReadyStatus());
  });

  for (final (name, pageSize) in [
    ('the first page', 25),
    ('a later page', 1),
  ]) {
    test('a deletion on $name that ends before the unfinished ones are read is '
        'a receipt, and nothing is said to have failed', () async {
      final h = await DeletionsHarness.create();
      h
        ..pageSize = pageSize
        ..serverHas('new', 'succeeded', createdAt: 200)
        ..serverHas('old', 'succeeded', createdAt: 50);
      await h.showsPage();
      h.serverHas('elsewhere', 'running', createdAt: 100);
      final list = h.api.onListUnfinished;
      h.api.onListUnfinished = (after, limit) {
        h.serverEnds('elsewhere', 'succeeded', itemStatus: 'deleted');
        return list(after, limit);
      };
      if (pageSize == 1) {
        h.commands.loadMore();
      } else {
        await h.closePage();
        h.openPage();
      }

      final state = await h.shows(
        (state) => state.second.contains('elsewhere'),
      );

      expect(state.second, containsAllInOrder(['new', 'elsewhere']));
      expect(state.first, isEmpty);
      expect((await h.showsRead()).moreStatus, const ReadyStatus());
      expect(
        h.states.map((state) => state.moreStatus),
        everyElement(isNot(isA<ErrorStatus>())),
      );
    });
  }

  test('deletions under way that the network dropped are asked for again once '
      'the app is online again', () async {
    final h = await DeletionsHarness.create();
    h.pageSize = 1;
    h.serverHas('elsewhere', 'running', createdAt: 100);
    h.serverHas('new', 'succeeded', createdAt: 200);
    final list = h.api.onListUnfinished;
    h.api.onListUnfinished = (_, _) async =>
        throw NetworkException('down', attemptsMade: 1);
    expect((await h.showsPage()).first, isEmpty);
    h.api.onListUnfinished = list;

    h
      ..goOffline()
      ..goOnline();

    final state = await h.shows((state) => state.notInReceipts.isNotEmpty);
    expect(state.first, ['elsewhere']);
    expect(state.second, ['new']);
  });

  test('a track without a known name is left out of the names, and one that is '
      'really called so is not', () async {
    final h = await DeletionsHarness.create();
    h.serverHas(
      'elsewhere',
      'running',
      createdAt: 100,
      tracks: {unknownTrackName: 'running', ' ': 'running'},
    );
    await h.showsPage();

    h.commands.openNotInReceipts('elsewhere');
    final state = await h.shows(
      (state) =>
          state.notInReceipts.isNotEmpty &&
          state.notInReceipts.single.details!.tracks.last.title != null,
    );

    final row = state.notInReceipts.single;
    expect(row.namesText, unknownTrackName);
    expect(row.countText, '2 tracks');
    expect([
      for (final track in row.details!.tracks) track.title,
    ], everyElement(unknownTrackName));
  });
});

void _movingTests() => group('from one part to the other', () {
  test('a deletion that finishes stays in the first part until the first page '
      'of receipts has it, and is never in neither part', () async {
    final h = await DeletionsHarness.create();
    final id = await h.delete(['a']);
    await h.showsPage();
    expect(h.historyReads, [null]);
    final gate = Completer<void>();
    h.historyGate = gate.future;

    h.serverEnds(id, 'succeeded', itemStatus: 'deleted');
    await h.poll();
    await h.historyAsked(2);
    final waiting = await h.shows(
      (state) => state.notInReceipts.any((row) => row.statusText == 'Deleted'),
    );
    expect(waiting.second, isEmpty);
    gate.complete();
    final state = await h.showsRead();

    expect(state.first, isEmpty);
    expect(state.second, [id]);
    expect(h.historyReads, [null, null]);
    for (final shown in h.states.skipWhile((it) => it.notInReceipts.isEmpty)) {
      expect([...shown.first, ...shown.second], [id]);
    }
  });

  test('a deletion that finishes while a page is being read has the first page '
      'read once more after it', () async {
    final h = await DeletionsHarness.create();
    final id = await h.delete(['a']);
    final gate = Completer<void>();
    h.historyGate = gate.future;
    h.openPage();
    await h.historyAsked(1);

    h.serverEnds(id, 'failed', itemStatus: 'busy');
    await h.poll();
    await h.shows((state) => state.notInReceipts.single.needsAttention);
    gate.complete();
    final state = await h.shows((state) => state.receipts.isNotEmpty);

    expect(h.historyReads, [null, null]);
    expect(state.first, isEmpty);
    expect(state.receipts.single.statusText, 'Nothing was deleted');
  });

  test('a receipt that was opened on an earlier visit does not come back in '
      'the first part', () async {
    final h = await DeletionsHarness.create();
    h.serverHas('old', 'partial', createdAt: 100);
    await h.showsPage();
    h.commands.openReceipt('old');
    await h.shows((state) => state.row('old').details?.tracks.length == 1);
    await h.closePage();
    h.states.clear();

    final state = await h.showsPage();

    expect(state.second, ['old']);
    expect(state.receipts.single.details, isNull);
    expect(h.states.expand((state) => state.notInReceipts), isEmpty);
  });

  test('coming back to the page reads its first receipts again', () async {
    final h = await DeletionsHarness.create();
    await h.showsPage();
    h.serverHas('new', 'succeeded', createdAt: decemberSecond);

    h.openPage();

    final state = await h.shows((state) => state.receipts.isNotEmpty);
    expect(state.second, ['new']);
  });
});

void _manyStepsTests() => group('many steps', () {
  for (final seed in [1, 2, 3]) {
    test(
      'over many deletions, pages and failures each deletion is in one part, '
      'or below the receipts loaded so far (seed $seed)',
      () async {
        final h = await DeletionsHarness.create();
        final random = Random(seed);
        h.pageSize = 2;
        final running = <String>[];
        final all = <String>[];
        await h.showsPage();

        for (var step = 0; step < 40; step++) {
          h.historyError = random.nextInt(4) == 0
              ? apiError(500, 'server_error', retryable: false)
              : null;
          switch (random.nextInt(4)) {
            case 0:
              final id = await h.delete([random.nextBool() ? 'a' : 'b']);
              running.add(id);
              all.add(id);
            case 1 when running.isNotEmpty:
              final id = running.removeAt(random.nextInt(running.length));
              h.serverEnds(id, 'succeeded', itemStatus: 'deleted');
              await h.poll();
            case 2:
              h.commands.loadMore();
            default:
              h.commands.pressTryAgain();
          }
          final state = await h.shows(
            (state) =>
                state.moreStatus is! LoadingStatus &&
                state.status is! LoadingStatus &&
                running.every(state.first.contains),
          );
          final shown = [...state.first, ...state.second];
          expect(shown.toSet(), hasLength(shown.length));
          // The ids count up with the time of the deletions.
          int age(String id) => all.indexOf(id);
          expect(
            state.second,
            [...state.second]..sort((a, b) => age(b).compareTo(age(a))),
          );
          for (final missing in all.where((id) => !shown.contains(id))) {
            expect(state.hasMore, isTrue);
            expect(age(missing), lessThan(age(state.second.last)));
          }
        }
      },
    );
  }
});

void _statusTests() => group('the page', () {
  test('a page without any deletion says so, and only once the receipts are '
      'read', () async {
    final h = await DeletionsHarness.create();
    h.openPage();
    expect(h.state.status, const LoadingStatus());

    final state = await h.showsRead();

    expect(state.status, const EmptyStatus(message: noDeletionsText));
  });

  test('a receipt has the time of its deletion on this device, its state and '
      'its number of tracks', () async {
    final h = await DeletionsHarness.create();
    h.serverHas(
      'kept',
      'partial',
      createdAt: decemberSecond,
      tracks: {'Ember': 'deleted', 'Fern': 'busy'},
    );
    h.serverHas('gone', 'succeeded', createdAt: decemberSecond - 60);

    final [kept, gone] = (await h.showsPage()).receipts;

    expect(kept.dateText, '2 Dec 2026, 5:12 PM');
    expect(kept.statusText, 'Some tracks were not deleted');
    expect(kept.countText, '2 tracks');
    expect(kept.needsAttention, isTrue);
    expect(gone.dateText, '2 Dec 2026, 5:11 PM');
    expect(gone.statusText, 'Deleted');
    expect(gone.countText, '1 track');
    expect(gone.needsAttention, isFalse);
  });
});

void main() {
  _firstPartTests();
  _elsewhereTests();
  _movingTests();
  _manyStepsTests();
  _statusTests();
}
