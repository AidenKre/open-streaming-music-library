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
