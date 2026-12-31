// A file the library already has, sent again as an upload of its own: what is
// sent, where its row stands, what a restart, a second press and a refusal
// leave, and which file and which row it takes.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart';
import '../../helpers/upload_state_chips.dart';

/// SHA-256 of "abc".
const _shaAbc =
    'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

Future<UploadHarness> _harness() async {
  final h = await UploadHarness.create();
  addTearDown(h.dispose);
  return h;
}

/// A row of the picked file [name], whose content is "abc", in [state].
Future<FileUploadSource> _seedRow(
  UploadHarness h,
  String itemUuid, {
  String name = 'song.flac',
  String state = 'duplicate',
  String? runId,
}) async {
  final source = await h.file(name, 'abc');
  await h.store.insertAll(h.token, [
    NewUploadIntent(
      itemUuid: itemUuid,
      batchUuid: 'batch-of-$itemUuid',
      selectionIndex: 0,
      displayName: name,
      runId: runId,
      descriptor: UploadSourceDescriptor(
        path: source.path,
        length: 3,
        sha256: _shaAbc,
        mtimeMs: source.mtimeMs,
      ),
    ),
  ], state: .of(state));
  return source;
}

Future<List<UploadIntentRecord>> _listed(
  UploadHarness h, [
  UploadFilter filter = UploadFilter.all,
]) => h.store.page(h.token, offset: 0, limit: 10, filter: filter);

/// Every stored upload row and run, to see that nothing was written.
Future<List<Map<String, Object?>>> _stored(UploadHarness h) async => [
  for (final table in ['upload_intents', 'upload_runs', 'durable_submissions'])
    for (final r in await h.db.customSelect('SELECT * FROM $table').get())
      r.data,
];

/// The app starts again on the same database, with the server verified.
Future<void> _restart(UploadHarness h) async {
  await h.manager.quiesce();
  h.manager = h.build()..start();
  await h.verify();
}

/// The server's memory of what it was sent, over the fake API.
class _Server {
  _Server(this._api) {
    final accept = _api.onAllocate;
    _api.onAllocate = (body) async {
      final answer = await accept(body);
      batches.add(answer.batch.batchUuid);
      if (losesNextAllocationAnswer) {
        losesNextAllocationAnswer = false;
        throw _lost;
      }
      return answer;
    };
    _api.onGetBatch = (batch) async => batches.contains(batch)
        ? UploadBatch.fromJson(batchJson(batch))
        : throw apiError(404, 'upload_batch_not_found');
    _api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(item, state: tracks.contains(item) ? 'imported' : 'allocated'),
    );
  }

  static final _lost = NetworkException('lost', attemptsMade: 1);

  final FakeUploadsApi _api;
  final batches = <String>{};

  /// The items whose bytes arrived: each is a track.
  final tracks = <String>[];
  bool losesNextAllocationAnswer = false;

  /// Takes the bytes of the next file that is sent.
  Future<void> receiveFile({bool losesAnswer = false}) async {
    final put = await _api.putEntered(count: tracks.length + 1);
    tracks.add(put.itemUuid);
    losesAnswer ? put.fail(_lost) : put.complete(state: 'imported');
  }
}

void main() {
  _sendTests();
  _restartTests();
  _refusalTests();
  _limitTests();
  _fileTests();
  _offerTests();
  _placeTests();
  _nameTests();
}

void _sendTests() {
  test('the file goes out in an upload of its own that asks for the copy, and '
      'the server is not asked whether it has the file', () async {
    final h = await _harness();
    final known = FakeKnownFiles(
      answer: (files) async => {
        for (final f in files) f: KnownFileStatus.inLibrary,
      },
    );
    h.known = known;
    await h.manager.quiesce();
    h.manager = h.build();
    // The files of its own run wait for a folder: the new one must not.
    await seedUploadRun(
      h.db,
      runId: 'r-folder',
      bindingToken: h.token,
      kind: 'folder',
      state: 'needs_folder',
    );
    await _seedRow(h, 'old', runId: 'r-folder');
    await h.verify();

    expect(await h.manager.uploadAnyway('old'), ReselectOutcome.accepted);
    final put = await h.api.putEntered();

    final row = (await _listed(h)).single;
    expect(put.itemUuid, row.itemUuid);
    expect(row.itemUuid, isNot('old'));
    expect(jsonDecode(h.api.allocations.single), {
      'batch_uuid': row.batchUuid,
      'auto_import': true,
      'import_duplicates': true,
      'items': [
        {
          'item_uuid': row.itemUuid,
          'filename': 'song.flac',
          'byte_length': 3,
          'sha256': _shaAbc,
        },
      ],
    });
    expect(known.calls, isEmpty);
    final run = (await h.runs.find(h.token, row.runId!))!;
    expect((run.kind, run.state), ('files', 'sending'));
    expect((run.filesFound, run.filesPrepared), (1, 1));
  });

  test('the new row stands where the old one stood, and is as young as the '
      'press for the clean-up', () async {
    final h = await _harness();
    for (final (item, name) in [
      ('i-3', 'z.flac'),
      ('i-2', 'm.flac'),
      ('i-1', 'a.flac'),
    ]) {
      await _seedRow(h, item, name: name);
      h.clock.advance(const Duration(seconds: 10));
    }

    await h.manager.uploadAnyway('i-2');

    final rows = await _listed(h);
    expect(
      [for (final r in rows) r.displayName],
      ['z.flac', 'm.flac', 'a.flac'],
    );
    expect(rows[1].itemUuid, isNot('i-2'));
    // The clock starts at 9 s and each of the three rows took 10 s.
    expect((rows[1].createdAtMs, rows[1].updatedAtMs), (19000, 39000));
  });

  test(
    'pressed twice at once and once more later, it makes one upload',
    () async {
      final h = await _harness();
      await _seedRow(h, 'old');
      await h.verify();

      final outcomes = await Future.wait([
        h.manager.uploadAnyway('old'),
        h.manager.uploadAnyway('old'),
      ]);
      await h.api.putEntered();
      outcomes.add(await h.manager.uploadAnyway('old'));
      await h.settlePass();

      expect(
        outcomes,
        unorderedEquals([
          ReselectOutcome.accepted,
          ReselectOutcome.notNeeded,
          ReselectOutcome.notNeeded,
        ]),
      );
      expect(await _listed(h), hasLength(1));
      expect(await h.runs.forBinding(h.token), hasLength(1));
      expect(h.api.allocations, hasLength(1));
      expect(h.api.puts, hasLength(1));
    },
  );
}

enum _StopAfter { rowWritten, allocationSent, fileSent }

void _restartTests() {
  for (final stop in _StopAfter.values) {
    test('a stop after the step ${stop.name} and a new start end in one upload '
        'and one track', () async {
      final h = await _harness();
      final server = _Server(h.api);
      await _seedRow(h, 'old');
      // Not verified yet, the server is sent nothing.
      if (stop != _StopAfter.rowWritten) await h.verify();
      server.losesNextAllocationAnswer = stop == _StopAfter.allocationSent;

      await h.manager.uploadAnyway('old');
      switch (stop) {
        case _StopAfter.rowWritten:
          await h.pump();
          expect(h.api.allocations, isEmpty);
        case _StopAfter.allocationSent:
          await h.settlePass();
          expect(h.api.puts, isEmpty);
        case _StopAfter.fileSent:
          await server.receiveFile(losesAnswer: true);
      }
      await _restart(h);
      if (stop != _StopAfter.fileSent) await server.receiveFile();

      final row = (await _listed(h)).single;
      final ended = await h.store
          .watchPage(h.token, offset: 0, limit: 10)
          .firstWhere((rows) => rows.single.lastState == 'imported');
      expect(server.tracks, [ended.single.itemUuid]);
      expect(server.batches, [row.batchUuid]);
      expect(h.api.allocations, hasLength(1));
      expect(h.api.puts, hasLength(1));
      expect(await h.manager.uploadAnyway('old'), ReselectOutcome.notNeeded);
    });
  }
}

void _refusalTests() {
  for (final (status, code) in [
    (413, 'storage_limit_exceeded'),
    (403, 'permission_refused'),
  ]) {
    test('refused with $code, the new row is a failed one and the old one '
        'does not return', () async {
      final h = await _harness();
      h.api.onAllocate = (_) async =>
          throw apiError(status, code, retryable: false);
      await _seedRow(h, 'old');
      await h.verify();

      await h.manager.uploadAnyway('old');
      await h.settlePass();
      await _restart(h);

      final row = (await _listed(h)).single;
      expect(row.itemUuid, isNot('old'));
      expect((row.lastState, row.lastErrorCode), ('rejected', code));
      expect(
        [for (final r in await _listed(h, UploadFilter.failed)) r.itemUuid],
        [row.itemUuid],
      );
      expect((await h.runs.find(h.token, row.runId!))!.state, 'done');
    });
  }
}

void _limitTests() {
  test('over the storage limit, its run says once how many files were not '
      'sent and why, also after a restart, and a run refused for another '
      'reason does not', () async {
    for (final (code, said) in [
      (
        'storage_limit_exceeded',
        'Not uploaded, over your storage limit: 1 file',
      ),
      ('permission_refused', null),
    ]) {
      final h = await _harness();
      h.api.onAllocate = (_) async =>
          throw apiError(413, code, retryable: false);
      await _seedRow(h, 'old');
      await h.verify();

      await h.manager.uploadAnyway('old');
      await h.settlePass();
      await _restart(h);
      await h.settlePass();

      final run = (await h.runs.forBinding(h.token)).single;
      final byState = (await h.store.runCounts(h.token))[run.runId]!;
      expect(notUploadedText(UploadRunSummary(run, byState)), said);
      expect(byState, {UploadItemState.rejected: 1});
    }
  });
}

void _fileTests() {
  test('a file that cannot be read is asked for: nothing changes until the '
      'same file is picked, and then that one is sent', () async {
    final h = await _harness();
    final source = await _seedRow(h, 'old');
    await h.verify();
    final before = await _stored(h);
    h.deleteFile(source);

    // The person may close the picker now: nothing was written.
    expect(await h.manager.uploadAnyway('old'), ReselectOutcome.unreadable);
    expect(await _stored(h), before);
    for (final other in ['abd', 'abcd']) {
      expect(
        await h.manager.uploadAnyway(
          'old',
          picked: await h.file('song.flac', other),
        ),
        ReselectOutcome.differentFile,
      );
      // Also when it lies where the file was.
      expect(
        await h.manager.uploadAnyway('old'),
        ReselectOutcome.differentFile,
      );
    }
    expect(await _stored(h), before);

    final same = await h.file('copy.flac', 'abc');
    expect(
      await h.manager.uploadAnyway('old', picked: same),
      ReselectOutcome.accepted,
    );
    await h.api.putEntered();
    final row = (await _listed(h)).single;
    expect((row.displayName, row.sourcePath), ('song.flac', same.path));
    expect(h.opened.last, same.path);
  });
}

void _offerTests() {
  test('only a picked file the library had offers it, not one without a '
      'digest nor a file of a ZIP', () {
    bool offers(UploadIntentRecord r) =>
        offersUploadAnyway(r.state, bytesHere: r.bytesOnThisDevice);

    expect(
      {
        for (final state in [...chipOfState.keys, 'teleporting'])
          if (offers(intentRecord('i', state: state, expectedSha256: _shaAbc)))
            state,
      },
      {'duplicate'},
    );
    expect(offers(intentRecord('i', state: 'duplicate')), isFalse);
    expect(
      offers(
        intentRecord(
          'i',
          state: 'duplicate',
          expectedSha256: _shaAbc,
          parentItemUuid: 'zip',
        ),
      ),
      isFalse,
    );
  });

  test('a press on a row that does not offer it changes nothing', () async {
    final h = await _harness();
    await _seedRow(h, 'imported', state: 'imported');
    await _seedRow(h, 'failed', state: 'failed');
    await h.store.adoptChildren(h.token, [
      UploadItem.fromJson(
        itemJson('adopted', state: 'duplicate', expectedBytes: 3),
      ),
    ]);
    final before = await _stored(h);
    final same = await h.file('song.flac', 'abc');

    for (final item in ['imported', 'failed', 'adopted', 'gone']) {
      expect(
        await h.manager.uploadAnyway(item, picked: same),
        ReselectOutcome.notNeeded,
        reason: item,
      );
    }
    expect(await _stored(h), before);
  });
}

void _placeTests() {
  test('files stored at once keep their order when the first and the middle '
      'one are sent again', () async {
    final h = await _harness();
    const names = ['z.flac', 'm.flac', 'a.flac'];
    await h.store.insertAll(h.token, [
      for (final (i, name) in names.indexed)
        NewUploadIntent(
          itemUuid: 'i-$i',
          batchUuid: 'batch',
          selectionIndex: i,
          displayName: name,
          descriptor: UploadSourceDescriptor(
            path: (await h.file(name, 'abc')).path,
            length: 3,
            sha256: _shaAbc,
            mtimeMs: null,
          ),
        ),
    ], state: UploadItemState.duplicate);

    await h.manager.uploadAnyway('i-0', picked: await h.file('z.flac', 'abc'));
    await h.manager.uploadAnyway('i-1', picked: await h.file('m.flac', 'abc'));

    expect([for (final r in await _listed(h)) r.displayName], names);
  });
}

void _nameTests() {
  test('an upload of one file carries its name, also when it is sent again; '
      'one of two files does not', () async {
    final h = await _harness();
    await _seedRow(h, 'old', name: 'again.flac');

    await h.manager.uploadAnyway('old');
    h.clock.advance(const Duration(seconds: 1));
    await h.manager.addFiles([await h.file('one.flac', 'one')]);
    h.clock.advance(const Duration(seconds: 1));
    await h.manager.addFiles([
      await h.file('two.flac', 'two'),
      await h.file('three.flac', 'three'),
    ]);

    expect(
      [for (final run in await h.runs.forBinding(h.token)) run.label],
      ['again.flac', 'one.flac', 'Selected files'],
    );
  });
}
