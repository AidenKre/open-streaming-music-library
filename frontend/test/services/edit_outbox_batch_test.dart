// One edit of every track of an album or an artist in the edit outbox: what is
// stored, its place among the edits of single tracks, and how it is undone.
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/server_binding_gate.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/query_probes.dart';
import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  _storedTests();
  _orderTests();
  _takeBackTests();
  _flushTests();
  _indexTests();
}

Future<BatchFieldsEdit> _batchToSend(EditOutboxHarness h) async {
  final next = await h.db.takeBatchToSend(
    leavingOut: const {},
    syncedTo: 0,
    syncedFor: {for (final entry in await h.entries()) entry.id},
  );
  return (next! as ReadyBatch).batch as BatchFieldsEdit;
}

void _storedTests() {
  group('a stored batch', () {
    test('survives a restart with its id, tracks, base revisions, values, '
        'write mode and place in the order', () async {
      final dir = await Directory.systemTemp.createTemp('osml-outbox-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/database.db');
      final db = AppDatabase(NativeDatabase(file));
      final first = await EditOutboxHarness.seeded(db);
      await first.editTrack('a', {'title': 'Before'});
      final id = await first.outbox.enqueueBatch(
        target: firstAlbum,
        tracks: const [
          BatchEditTrack(uuidId: 'b', baseRevision: 12),
          BatchEditTrack(uuidId: 'a', baseRevision: null),
        ],
        edit: const MetadataEdit.empty().set('genre', 'Jazz').set('year', null),
        writeMode: EditWriteMode.dbAndMaster,
      );
      await db.close();

      final reopened = AppDatabase(NativeDatabase(file));
      addTearDown(reopened.close);
      final second = EditOutboxHarness(reopened);
      await second.editTrack('a', {'title': 'After'});
      final entries = await second.entries();
      expect([for (final e in entries) e.uuidId ?? e.batchId], ['a', id, 'a']);

      await reopened.deleteEdit(entries.first.id);
      final batch = await _batchToSend(second);
      expect(batch.batchId, id);
      expect(batch.target, firstAlbum);
      expect(
        [for (final t in batch.tracks) (t.uuidId, t.baseRevision)],
        [('b', 12), ('a', null)],
      );
      expect(batch.values, {'genre': 'Jazz', 'year': null});
      expect(batch.writeMode, EditWriteMode.dbAndMaster);
    });

    test('shows its values at once on each of its tracks, in search too, and '
        'nowhere else', () async {
      final h = await EditOutboxHarness.seeded(testDatabase());
      await h.editTrack('a', {'genre': 'Rock'});
      await h.editAll(
        theBand,
        ['b', 'a'],
        {'artist': 'Quintet', 'genre': null},
      );

      expect(await h.shown('b', 'artist'), 'Quintet');
      expect(await h.shown('a', 'artist'), 'Quintet');
      expect(await h.shown('a', 'genre'), isNull);
      expect(await h.shown('a', 'title'), 'Noon');
      expect(await h.shown('c', 'artist'), 'The Band');
      expect(await h.foundTracks('Quintet'), {'a', 'b'});
      expect(await h.foundTracks('Band'), {'c', 's'});
    });

    test('is queued without the tracks this device no longer has, and not at '
        'all when it has nothing to do', () async {
      final h = await EditOutboxHarness.seeded(testDatabase());
      Future<String?> queue(List<String> tracks, MetadataEdit edit) =>
          h.outbox.enqueueBatch(
            target: firstAlbum,
            tracks: [
              for (final t in tracks)
                BatchEditTrack(uuidId: t, baseRevision: 1),
            ],
            edit: edit,
            writeMode: EditWriteMode.dbOnly,
          );
      final genre = const MetadataEdit.empty().set('genre', 'Jazz');

      expect(await queue(['a'], const MetadataEdit.empty()), isNull);
      expect(await queue(['gone'], genre), isNull);
      expect(await h.entries(), isEmpty);

      expect(await queue(['gone', 'a'], genre), isNotNull);
      final batch = await _batchToSend(h);
      expect([for (final t in batch.tracks) t.uuidId], ['a']);
    });

    test('an empty edit that writes the files is queued', () async {
      final h = await EditOutboxHarness.seeded(testDatabase());
      await h.editAll(firstAlbum, ['a'], {}, mode: EditWriteMode.dbAndMaster);
      expect((await _batchToSend(h)).values, isEmpty);
    });

    test('changes nothing once the session is gone', () async {
      final h = await EditOutboxHarness.seeded(testDatabase());
      final id = await h.editAll(firstAlbum, ['a'], {'genre': 'Jazz'});
      await ServerBindingRepository(h.db).fence();

      await expectLater(
        h.editAll(firstAlbum, ['a'], {'genre': 'Blues'}),
        throwsA(isA<BindingFencedException>()),
      );
      await expectLater(
        h.outbox.resolveTakeServer((await h.batchEntry(id)).id),
        throwsA(isA<BindingFencedException>()),
      );
      expect(await h.shown('a', 'genre'), 'Jazz');
      expect(await h.entries(), hasLength(1));
    });
  });
}

void _orderTests() {
  group('the order of edits', () {
    late EditOutboxHarness h;
    setUp(() async => h = await EditOutboxHarness.seeded(testDatabase()));

    test('a track edit, a batch and a second edit of the same field end, '
        'applied in the stored order, with the second value', () async {
      await h.editTrack('a', {'genre': 'First'});
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Batch'});
      await h.editTrack('a', {'genre': 'Second'});

      final entries = await h.entries();
      expect(
        [for (final e in entries) (jsonDecode(e.valuesJson) as Map)['genre']],
        ['First', 'Batch', 'Second'],
      );
      expect(await h.shown('a', 'genre'), 'Second');
      expect(await h.shown('b', 'genre'), 'Batch');
    });

    test('an edit joins the waiting edit of its track unless a batch with '
        'that track came in between', () async {
      await h.editTrack('a', {'title': 'One'}, mode: EditWriteMode.dbAndMaster);
      await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
      await h.editTrack('a', {'genre': 'Rock'}, baseRevision: 5);
      expect(await h.entries(), hasLength(2), reason: "the batch has no 'a'");

      await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
      await h.editTrack('a', {'title': 'Two'}, baseRevision: 6);
      await h.editTrack('a', {'year': 1999}, baseRevision: 8);

      final own = [
        for (final e in await h.entries())
          if (e.uuidId == 'a') e,
      ];
      expect(
        [for (final e in own) jsonDecode(e.valuesJson)],
        [
          {'title': 'One', 'genre': 'Rock'},
          {'title': 'Two', 'year': 1999},
        ],
      );
      expect(
        [for (final e in own) (e.writeMode, e.baseRevision)],
        [('db_and_master', 1), ('db_only', 6)],
      );
    });

    test('an edit joins the waiting edit of its track when the batch in '
        'between was refused', () async {
      await h.editTrack('a', {'title': 'One'});
      final id = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
      await h.refuse(id);
      await h.editTrack('a', {'title': 'Two'});
      final own = (await h.entries()).singleWhere((e) => e.uuidId == 'a');
      expect(jsonDecode(own.valuesJson), {'title': 'Two'});
    });

    test('a save asks about the files only when the edit it joins writes '
        'them', () async {
      final edit = const MetadataEdit.empty().set('title', 'New');
      Future<EditSavePlan> plan() =>
          h.outbox.planSave('a', edit, EditWriteMode.dbOnly);

      await h.editTrack('a', {'title': 'X'}, mode: EditWriteMode.dbAndMaster);
      expect(await plan(), EditSavePlan.confirmMasterWrite);
      await h.editAll(
        firstAlbum,
        ['a', 'b'],
        {'genre': 'Jazz'},
        mode: EditWriteMode.dbAndMaster,
      );
      expect(await plan(), EditSavePlan.ready);
    });
  });
}

void _takeBackTests() {
  group('taking a batch back', () {
    late EditOutboxHarness h;
    setUp(() async => h = await EditOutboxHarness.seeded(testDatabase()));

    test('restores every track to its own value from before and keeps a later '
        'edit, also one with the same value', () async {
      await h.editTrack('a', {'genre': 'Rock'});
      final id = await h.editAll(
        theBand,
        ['c', 'b', 'a', 's'],
        {'genre': 'Jazz', 'year': 2001},
      );
      await h.editTrack('b', {'genre': 'Folk'});
      await h.editTrack('c', {'genre': 'Jazz'});

      await h.takeBack(id);

      expect(
        {
          for (final t in ['a', 'b', 'c', 's']) t: await h.shown(t, 'genre'),
        },
        {'a': 'Rock', 'b': 'Folk', 'c': 'Jazz', 's': null},
      );
      expect(await h.shown('b', 'year'), isNull);
      expect([for (final e in await h.entries()) e.uuidId], ['a', 'b', 'c']);
      expect(await h.db.select(h.db.pendingBatchTracks).get(), isEmpty);
    });

    test('leaves a field alone that a sync has written since', () async {
      final id = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
      await h.db.applyOptimisticTrackEdit('a', {'genre': 'Server'});
      await h.takeBack(id);
      expect(await h.shown('a', 'genre'), 'Server');
      expect(await h.shown('b', 'genre'), isNull);
    });

    test('restores a field that a later, refused edit also touched', () async {
      final id = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
      await h.refuse(await h.editAll(firstAlbum, ['a'], {'genre': 'Folk'}));
      expect(await h.shown('a', 'genre'), 'Jazz');
      await h.takeBack(id);
      expect(await h.shown('a', 'genre'), isNull);
    });

    // Whatever is taken back, in any order, what is shown is always the
    // starting library with the edits that are left applied in their order.
    for (final order in const [
      [0, 1, 2],
      [0, 2, 1],
      [1, 0, 2],
      [1, 2, 0],
      [2, 0, 1],
      [2, 1, 0],
    ]) {
      test('three batches taken back in the order $order always show the '
          'ones left', () async {
        const batches = [
          {'genre': 'G1', 'year': 1991},
          {'genre': 'G2', 'title': 'T2'},
          {'year': 1993, 'title': 'T3', 'genre': 'G1'},
        ];
        final ids = [
          for (final values in batches)
            await h.editAll(firstAlbum, ['a', 'b'], values),
        ];
        final left = {0, 1, 2};
        for (final i in order) {
          await h.takeBack(ids[i]);
          left.remove(i);
          final shown = await h.db.readEditableColumns('a');
          expect(shown, {
            ...shown,
            ...{'genre': null, 'year': null, 'title': 'Noon'},
            for (final j in left) ...batches[j],
          }, reason: 'without $i');
          final albumYear = [for (final j in left) ?batches[j]['year']];
          expect((await h.albumRows())[3], (
            'Morning',
            albumYear.lastOrNull ?? 1970,
          ), reason: 'without $i');
        }
      });
    }
  });
}

void _flushTests() {
  test('a flush sends no batch, and no track edit that follows one unless the '
      'batch was refused', () async {
    final db = testDatabase();
    final server = StampedServer()..stamp = null;
    final h = await EditOutboxHarness.seeded(
      db,
      container: testContainer(
        db: db,
        api: server.client,
        offline: false,
        overrides: [autoVerifiedGateOverride()],
      ),
    );
    await h.editTrack('b', {'title': 'Sent'});
    final refused = await h.editAll(otherAlbum, ['c'], {'genre': 'Folk'});
    await h.refuse(refused);
    final id = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
    await h.editTrack('b', {'genre': 'Behind'});
    await h.editTrack('c', {'title': 'Sent too'});

    final gate = h.container.read(serverBindingGateProvider);
    final token = await gate.awaitVerified();
    await h.outbox.flushTrackEditsThen(token, () async => true);

    expect(server.requests, ['PATCH /tracks/b', 'PATCH /tracks/c']);
    expect(
      [for (final e in await h.entries()) e.uuidId ?? e.batchId],
      [refused, id, 'b'],
    );
  });
}

void _indexTests() {
  test('the edits of a track are looked up by its id, alone and in '
      'batches', () async {
    final recorder = SelectRecorder(capture: true);
    final db = testDatabase(interceptor: recorder);
    await db.customSelect('SELECT 1').get();
    recorder.reset();
    await db.writeModeOfSave(
      'a',
      const MetadataEdit.empty(),
      EditWriteMode.dbOnly,
    );
    await db.pendingWriteMode('a');
    await db.nextTrackEditToSend({});

    final lookups = [...recorder.statements];
    expect(lookups, hasLength(3));
    for (final lookup in lookups) {
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${lookup.sql}',
            variables: [for (final a in lookup.args) Variable(a)],
          )
          .get();
      final steps = [for (final r in plan) r.read<String>('detail')];
      for (final index in [
        'idx_pending_edits_uuid',
        'idx_pending_batch_tracks_uuid',
      ]) {
        expect(steps, contains(contains(index)), reason: lookup.sql);
      }
    }
  });
}
