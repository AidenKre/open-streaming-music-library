// What the app does with a waiting edit and with "Take server" while a proxy
// answers for the music server, which restarts.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';

const _proxyPage = '404 page not found';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _waitingEditTests();
  _waitingBatchTests();
  _maybeSavedBatchTests();
  _unreadSuccessTests();
  _takeServerTests();
}

void _waitingEditTests() {
  test('edits of single tracks wait and stay on screen while a proxy answers '
      'that they are not found, and are saved after that', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    server.http.proxyPage = _proxyPage;
    await h.editTrack('c', {'title': 'Late'});
    await h.editTrack('b', {'genre': 'Jazz'});
    await h.outbox.flush();
    expect(server.http.requestsMatching('PATCH'), [
      'PATCH /tracks/c',
      'PATCH /tracks/b',
    ]);
    expect(
      [for (final e in await h.entries()) (e.uuidId, e.status)],
      [('c', 'pending'), ('b', 'pending')],
    );
    expect(await h.waitingSentences(), isEmpty);
    expect(await h.shown('c', 'title'), 'Late');
    expect(await h.shown('b', 'genre'), 'Jazz');

    server.http.proxyPage = null;
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);
    expect(server.valuesOf('title')['c'], 'Late');
    expect(server.valuesOf('genre')['b'], 'Jazz');
  });
}

const _sendsBatch = 'POST /tracks/batch-edit';

void _waitingBatchTests() {
  test('an edit of an album waits and stays on screen while a proxy answers '
      'that it is not found and the sync works, and is saved after '
      'that', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    server.http
      ..proxyPage = _proxyPage
      ..proxiedRequests = _sendsBatch;
    final id = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'album': 'Sunrise', 'genre': 'Jazz'},
    );
    await h.outbox.flush();
    await h.sync();
    await h.outbox.sendBatches();
    expect(
      server.http.requestsMatching(_sendsBatch),
      hasLength(greaterThan(1)),
    );
    final entry = await h.batchEntry(id);
    expect((entry.status, entry.rejectionReason), ('pending', null));
    expect((await h.albumRows())[3]?.$1, 'Sunrise');
    expect(await h.shownOnAll('genre'), {
      'b': 'Jazz',
      'a': 'Jazz',
      'c': null,
      's': null,
    });

    server.http.proxyPage = null;
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);
    expect(server.saved, [id]);
    expect(server.valuesOf('album')['a'], 'Sunrise');
  });
}

void _maybeSavedBatchTests() {
  test('an edit of an album that was saved without an answer is sent again as '
      'it was after a proxy answered that it is not found', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server.loseAnswerOnce(saved: true);
    await h.outbox.flush();
    server.http
      ..proxyPage = _proxyPage
      ..proxiedRequests = _sendsBatch;
    await h.outbox.flush();
    // The batch would leave 'b' out if it could still be changed.
    server.change('b', {'artist': 'Other', 'album_artist': 'Other'});
    await h.sync();
    await h.outbox.sendBatches();

    server.http.proxyPage = null;
    await h.outbox.flush();
    expect(server.batches.last, server.batches.first);
    expect(server.saved, [id]);
    expect(server.conflicts, 0);
    expect(await h.entries(), isEmpty);
    expect(server.http.requestsMatching('PATCH'), isEmpty);
    expect(await h.shown('b', 'artist'), 'Other');
    expect(await h.shown('b', 'genre'), 'Jazz');
  });
}

void _unreadSuccessTests() {
  test('an edit of an album that may have been saved by an answer that does '
      'not say so is sent again as it was', () async {
    for (final answer in <(int, Object)>[
      (200, ['saved']),
      (500, {'detail': 'Internal Server Error'}),
    ]) {
      final server = EditServer();
      final h = await EditOutboxHarness.onServer(testDatabase(), server);
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      final held = server.holdOnce(savedFirst: true);
      final sending = h.outbox.flush();
      await held.arrived;
      held.release(answer);
      await sending;
      // The batch would leave 'b' out if it could still be changed.
      server.change('b', {'artist': 'Other', 'album_artist': 'Other'});
      await h.sync();
      await h.outbox.flush();
      final reason = 'after ${answer.$1}';
      expect(server.batches.last, server.batches.first, reason: reason);
      expect(server.saved, [id], reason: reason);
      expect(await h.entries(), isEmpty, reason: reason);
    }
  });
}

void _takeServerTests() {
  test('Take server deletes nothing while a proxy answers, asks again after '
      'the next sync, and deletes the track once the music server says that '
      'it is gone', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(
      testDatabase(),
      server,
      overrides: [
        // Holds none of the files.
        downloadDirectoryProvider.overrideWithValue(
          () async => Directory.systemTemp,
        ),
      ],
    );
    await markDownloaded(h.db, 'a');
    await h.container
        .read(queueRepositoryProvider)
        .createSessionFromExplicitList(
          sourceType: 'library',
          trackUuids: ['a', 'c'],
        );
    Future<List<String>> queued() async => [
      for (final item in await h.db.select(h.db.queueSessionItems).get())
        item.uuidId,
    ];
    Future<List<String?>> downloads() async => [
      for (final row in await h.db.select(h.db.tracks).get())
        if (row.filePath != null) row.uuidId,
    ];
    await h.editTrack('a', {'title': 'Mine'});
    server.change('a', {'title': 'Theirs'});
    await h.outbox.flush();

    server.http.proxyPage = _proxyPage;
    await h.outbox.resolveTakeServer((await h.entries()).single.id);
    expect((await h.entries()).single.status, 'take_server');
    expect(await h.shown('a', 'title'), 'Mine');
    expect(await queued(), unorderedEquals(['a', 'c']));
    expect(await downloads(), ['a']);

    // Gone, and no change says so: only the answer about the track itself.
    server.tracks.remove('a');
    server.http.proxyPage = null;
    await h.sync();
    expect(await h.entries(), isEmpty);
    expect((await h.shownOnAll('title')).keys, isNot(contains('a')));
    expect(await queued(), ['c']);
    expect(await downloads(), isEmpty);
  });
}
