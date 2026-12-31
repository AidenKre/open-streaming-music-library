// A library sync, new edits and the edits of whole albums and artists side by
// side: a batch request may take minutes, and nothing waits for it.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/test_database.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _whileSendingTests();
  _propertyTests();
}

void _whileSendingTests() {
  group('while a batch request runs', () {
    late EditServer server;
    late EditOutboxHarness h;
    setUp(() async {
      server = EditServer();
      h = await EditOutboxHarness.onServer(testDatabase(), server);
    });

    test('a new edit is saved at once and a sync finishes, and the sync '
        'leaves the values of both on the tracks', () async {
      await h.editTrack('a', {'title': 'Own'});
      await h.editAll(
        firstAlbum,
        ['b', 'a'],
        {'album': 'Sunrise', 'genre': 'Jazz'},
      );
      final held = server.holdOnce();
      final sending = h.outbox.flush();
      await held.arrived;

      await h.editTrack('b', {'title': 'New'});
      await h.editTrack('s', {'title': 'Elsewhere'});
      await h.sync(); // brings every track without the batch
      expect(server.http.requestsMatching('GET /changes'), hasLength(1));
      expect(server.valuesOf('title')['s'], 'Elsewhere');
      expect(await h.shown('a', 'genre'), 'Jazz');
      expect(await h.shown('b', 'genre'), 'Jazz');
      expect(await h.shown('b', 'title'), 'New');
      expect(await h.foundTracks('Sunrise'), {'a', 'b'});
      expect((await h.albumRows())[3]!.$1, 'Sunrise');

      held.release();
      await sending;
      expect(server.conflicts, 0);
      expect(server.batches, hasLength(1));
      expect(server.valuesOf('title')['b'], 'New');
      expect(await h.entries(), isEmpty);
    });

    test('a sync brings a newer version of a track; a refusal then goes back '
        'to that version', () async {
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz', 'year': 2001});
      final held = server.holdOnce();
      final sending = h.outbox.flush();
      await held.arrived;
      server.change('a', {'genre': 'Theirs'});
      await h.sync();
      expect(await h.shown('a', 'genre'), 'Jazz');

      held.release((422, {'detail': 'Locked.'}));
      await sending;
      expect(await h.shown('a', 'genre'), 'Theirs');
      expect(await h.shown('b', 'genre'), isNull);
      expect(await h.shown('a', 'year'), isNull);
    });
  });

  test("a batch that was saved before another device's change does not cover "
      'that change once its lost answer comes', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz', 'year': 2001});
    server.loseAnswerOnce(saved: true);
    await h.outbox.flush();
    server.change('a', {'genre': 'Theirs'});
    await h.sync();
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);
    expect(await h.shown('a', 'genre'), 'Theirs');
    expect(await h.shown('a', 'year'), 2001);
    expect(await h.shown('b', 'genre'), 'Jazz');
    expect(await h.track('a'), (revision: 4, staleDownload: false));
  });

  test("an edit made on another device's version, which a sync brought while "
      'the resend of a saved batch was under way, saves without a '
      'conflict', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server.loseAnswerOnce(saved: true);
    await h.outbox.flush();
    server
      ..change('a', {'genre': 'Theirs'})
      ..change('b', {'genre': 'Theirs'});
    final held = server.holdOnce();
    await h.sync();
    await held.arrived;
    final (revision: a, staleDownload: _) = await h.track('a');
    final (revision: b, staleDownload: _) = await h.track('b');
    await h.editTrack('a', {'title': 'Mine'}, baseRevision: a!);
    await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'year': 2001},
      revisions: {'a': a, 'b': b!},
    );
    held.release();
    await h.outbox.flush();
    expect(server.conflicts, 0);
    expect(server.valuesOf('title')['a'], 'Mine');
    expect(server.valuesOf('year')['b'], 2001);
    expect(await h.entries(), isEmpty);
  });

  test('a sync sends the queued batches after its pull and does not wait for '
      'the answer', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    final held = server.holdOnce();
    await h.sync();
    await held.arrived;
    expect(server.http.requests, ['GET /changes', 'POST /tracks/batch-edit']);
    held.release();
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);
  });
}

/// Edits of tracks, albums and the artist, with syncs, starts of the app and
/// lost or busy answers in between. Another album artist moves a track, so an
/// album or the artist can lose all it was edited with.
void _propertyTests() {
  const targets = [
    (firstAlbum, ['b', 'a']),
    (otherAlbum, ['c']),
    (theBand, ['b', 'a', 'c', 's']),
  ];
  const fields = ['title', 'genre', 'album_artist'];

  for (var seed = 0; seed < 12; seed++) {
    test("one person's edits always show, never conflict and all reach the "
        'server once (run $seed)', () async {
      final random = Random(seed);
      final db = testDatabase();
      final server = EditServer();
      var h = await EditOutboxHarness.onServer(db, server);
      final mine = {
        for (final track in server.tracks.values)
          track.seed.uuid: {for (final f in fields) f: track.fields[f]},
      };
      final batches = <String>[];

      Future<void> expectShown(String after) async {
        for (final f in fields) {
          expect(await h.shownOnAll(f), {
            for (final MapEntry(key: uuid, value: own) in mine.entries)
              uuid: own[f],
          }, reason: '$f after $after');
        }
      }

      for (var step = 0; step < 40; step++) {
        final values = {fields[random.nextInt(fields.length)]: 'v$step'};
        switch (random.nextInt(8)) {
          case 0 || 1:
            final uuid = mine.keys.elementAt(random.nextInt(mine.length));
            final (:revision, staleDownload: _) = await h.track(uuid);
            await h.editTrack(uuid, values, baseRevision: revision!);
            mine[uuid]!.addAll(values);
          case 2 || 3:
            final (target, uuids) = targets[random.nextInt(targets.length)];
            batches.add(
              await h.editAll(
                target,
                uuids,
                values,
                revisions: {
                  for (final u in uuids) u: (await h.track(u)).revision!,
                },
              ),
            );
            for (final uuid in uuids) {
              mine[uuid]!.addAll(values);
            }
          case 4:
            server.loseAnswerOnce(saved: random.nextBool());
          case 5:
            server.answerOnce(random.nextBool() ? serverBusy : diskFull);
          case 6:
            await h.sync();
            // The sync does not wait for the batches it sends; a start of the
            // app in a later step must not find the one before still at work.
            await h.outbox.sendBatches();
          case 7:
            if (random.nextBool()) h = EditOutboxHarness.online(db, server);
            await h.outbox.flush();
        }
        await expectShown('step $step');
      }

      // Each start uses up at least one of the answers that settle nothing.
      for (var i = 0; i < 40 && (await h.entries()).isNotEmpty; i++) {
        h = EditOutboxHarness.online(db, server);
        await h.outbox.flush();
      }
      expect(await h.entries(), isEmpty);
      expect(server.conflicts, 0);
      expect(batches, containsAll(server.saved));
      for (final f in fields) {
        expect(server.valuesOf(f), {
          for (final MapEntry(key: uuid, value: own) in mine.entries)
            uuid: own[f],
        });
      }
      await h.sync();
      await expectShown('the last sync');
    });
  }
}
