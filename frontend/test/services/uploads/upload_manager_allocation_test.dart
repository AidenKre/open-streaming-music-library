// The upload runner's pass and the allocation. A pass waits for the verified
// gate before building any request, never acts on an absent or cached uploads
// block or while offline, and sends each batch's frozen allocation through
// DurableSubmission: accepted → the batch's intents are `allocated`; rejected →
// `rejected` with the code; a lost answer → the batch status is asked first and
// the same frozen body is sent again only when the server never saw it. A 401
// is a wait (rows untouched, runner parked); an answer from another server
// leaves the rows exactly as they were and nothing more is sent.
import 'dart:convert';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/seed_upload_allocation.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/upload_manager_harness.dart';

/// After an allocation, a later step may already have started a transfer.
const _allocatedOrLater = {'allocated', 'transferring'};

Future<String?> _frozenBody(UploadHarness h, String batchUuid) async {
  final rows = await h.db
      .customSelect(
        'SELECT frozen_body_json FROM durable_submissions '
        'WHERE operation_uuid = ?',
        variables: [Variable.withString(batchUuid)],
      )
      .get();
  return rows.isEmpty ? null : rows.single.data['frozen_body_json'] as String?;
}

void main() {
  late UploadHarness h;

  setUp(() async => h = await UploadHarness.create());
  tearDown(() => h.dispose());

  test('nothing is built or sent before the gate verifies; then the batch '
      'is allocated once and its intents leave `allocating`', () async {
    final a = await h.file('a.flac', 'abc');
    final b = await h.file('b.flac', 'abcd');
    await h.manager.addFiles([a, b]);
    await h.pump();
    expect(h.api.calls, isEmpty);

    await verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);
    await h.settlePass();

    expect(h.api.allocationCalls, ['allocate u-1']);
    expect(h.api.callsBeforeVerified, 0);
    final states = await h.states();
    expect(states.keys, ['u-2', 'u-3']);
    expect(states.values, everyElement(isIn(_allocatedOrLater)));
    final sub = (await h.submissions()).firstWhere(
      (s) => s['operation_uuid'] == 'u-1',
    );
    expect(sub['kind'], 'upload_allocation');
    expect(sub['state'], 'accepted');
  });

  test('a pass parked at the gate: idle answers at once; waiting for the '
      'pass ends only after the gate verified and the pass sent', () async {
    final a = await h.file('a.flac', 'abc');
    await h.manager.addFiles([a]);
    await h.pump();
    expect(h.api.calls, isEmpty);

    await h.manager.idle();
    final order = <String>[];
    List<String>? sentWhenEnded;
    final ended = h.manager.idle(waitForPass: true).then((_) {
      order.add('pass ended');
      sentWhenEnded = h.api.allocationCalls;
    });
    await verifyGate(h.gate, url: 'http://test', instanceId: h.instanceId);
    order.add('verified');
    await ended;

    expect(order, ['verified', 'pass ended']);
    expect(sentWhenEnded, ['allocate u-1']);
  });

  test('a definitive refusal marks the batch rejected with its code and is '
      'never sent again', () async {
    await seedOneUploadAllocation(h, state: SubmissionState.prepared);
    h.api.onAllocate = (_) async =>
        throw apiError(413, 'upload_limit_exceeded', retryable: false);
    await h.verify();
    h.manager.request('seeded');
    await h.pump();

    final rows = await h.intents();
    expect(rows.single['last_state'], UploadIntentState.rejected);
    expect(rows.single['last_error_code'], 'upload_limit_exceeded');
    expect((await h.submissions()).single['state'], 'rejected');

    h.manager.request('again', bypassBackoff: true);
    await h.pump();
    expect(h.api.allocationCalls, ['allocate u-1']);
  });

  test('a lost answer: the intents stay allocating; the next pass asks for '
      'the batch first and resends the same body only when the server '
      'never saw it', () async {
    var first = true;
    final defaultAllocate = h.api.onAllocate;
    h.api.onAllocate = (body) async {
      if (first) {
        first = false;
        throw NetworkException('lost', attemptsMade: 1);
      }
      return defaultAllocate(body);
    };
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();

    expect((await h.intents()).single['last_state'], 'allocating');
    expect((await h.submissions()).single['state'], 'ambiguous');

    h.timers.fire(); // the runner's backoff retry
    await h.pump();

    expect(h.api.allocationCalls, [
      'allocate u-1',
      'getBatch u-1',
      'allocate u-1',
    ]);
    expect(h.api.allocations[1], h.api.allocations[0]);
    expect((await h.intents()).single['last_state'], isIn(_allocatedOrLater));
  });

  test('a lost answer the server did receive: resolved by the batch status, '
      'never allocated twice', () async {
    h.api.onAllocate = (_) async =>
        throw NetworkException('lost', attemptsMade: 1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();

    h.api.onGetBatch = (batch) async => UploadBatch.fromJson(batchJson(batch));
    h.timers.fire();
    await h.pump();

    expect(h.api.allocationCalls, ['allocate u-1', 'getBatch u-1']);
    expect(
      (await h.submissions()).singleWhere(
        (s) => s['kind'] == 'upload_allocation',
      )['state'],
      'accepted',
    );
    expect((await h.intents()).single['last_state'], isIn(_allocatedOrLater));
  });

  test('a 401 is a wait: rows are not failed, nothing is retried, later work '
      'sends nothing in this scope', () async {
    h.api.onAllocate = (_) async =>
        throw apiError(401, 'auth_required', retryable: false);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();

    final row = (await h.intents()).single;
    expect(row['last_state'], 'allocating');
    expect(row['last_error_code'], isNull);
    expect((await h.submissions()).single['state'], 'ambiguous');

    h.timers.fire();
    await h.manager.addFiles([await h.file('b.flac', 'abcd')]);
    h.manager.start();
    await h.pump();
    expect(h.api.allocationCalls, ['allocate u-1']);
  });

  // Another server at the address answered the 401. Once the bound server
  // is verified again, the session resumes the manager: an upload pass runs
  // in this scope and the allocation is asked about again.
  test('a 401 park is lifted when resumed: the next pass works', () async {
    final defaultAllocate = h.api.onAllocate;
    h.api.onAllocate = (_) async =>
        throw apiError(401, 'auth_required', retryable: false);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    final calls = h.api.calls.length;

    h.api.onAllocate = defaultAllocate;
    h.manager.resumeAfterBoundServerBack();
    h.manager.request('boundServerBack', bypassBackoff: true);
    await h.pump();
    expect(
      h.api.calls.length,
      greaterThan(calls),
      reason: 'the upload pass runs again',
    );
  });

  // A withheld token means nothing was sent: the rows stay as they were (not
  // "ambiguous"), and the next pass allocates with no status query first.
  test('the token withheld on the allocation: nothing was sent, the rows '
      'stay as they were, and the next pass allocates', () async {
    var first = true;
    final defaultAllocate = h.api.onAllocate;
    h.api.onAllocate = (body) async {
      if (first) {
        first = false;
        throw const TokenWithheldException();
      }
      return defaultAllocate(body);
    };
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();

    expect((await h.submissions()).single['state'], isNot('ambiguous'));

    h.timers.fire();
    await h.pump();
    expect(
      h.api.allocationCalls,
      ['allocate u-1', 'allocate u-1'],
      reason: 'no batch status query: nothing had been sent',
    );
    expect((await h.intents()).single['last_state'], isIn(_allocatedOrLater));
  });

  // One batch whose answer the app cannot read must not hold back the
  // batches behind it, nor the files already allocated.
  test('an allocation answer that cannot be read leaves the next batch '
      'allocated and a queued file sent', () async {
    String? unreadable;
    final defaultAllocate = h.api.onAllocate;
    h.api.onAllocate = (body) async {
      final batch = (jsonDecode(body) as Map<String, dynamic>)['batch_uuid'];
      if (unreadable == null || unreadable == batch) {
        unreadable = batch as String;
        throw const FormatException('unreadable answer');
      }
      return defaultAllocate(body);
    };
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.manager.addFiles([await h.file('b.flac', 'abcd')]);
    await h.pump();

    await h.verify(); // one pass: no backoff timer is fired
    await h.api.putEntered();

    final rows = await h.intents();
    final second = rows.firstWhere((r) => r['batch_uuid'] != unreadable);
    expect(h.api.allocationCalls, [
      'allocate $unreadable',
      'allocate ${second['batch_uuid']}',
    ]);
    expect(second['last_state'], isIn(_allocatedOrLater));
    expect(h.api.calls.where((c) => c.startsWith('putContent')), [
      'putContent ${second['item_uuid']}',
    ]);
  });

  test(
    'an unreadable item page at page entry does not stop the dispatch',
    () async {
      await h.dispose();
      final visible = ValueNotifier(false);
      h = await UploadHarness.create(visible: visible);
      h.api.onListBatches = (after) async => UploadBatchPage.fromJson({
        'batches': [batchJson('b-9', itemCount: 1)],
        'next_after': null,
      });
      h.api.onListItems = (batch, after) async =>
          throw const FormatException('unreadable page');
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      visible.value = true;
      await h.pump();

      await h.verify(); // one pass: no backoff timer is fired
      await h.api.putEntered();

      expect(h.api.calls, contains('listItems b-9'));
      final row = (await h.intents()).single;
      expect(row['last_state'], isIn(_allocatedOrLater));
      expect(h.api.calls.where((c) => c.startsWith('putContent')), [
        'putContent ${row['item_uuid']}',
      ]);
    },
  );

  test('an answer from another server leaves the rows exactly as they were '
      'and nothing more is sent', () async {
    h.feature = const AdvertisedFeature(
      UploadsFeature(
        version: 1,
        limits: UploadLimits(maxFilesPerBatch: 1, receivesPerDevice: 2),
      ),
      fromCache: false,
    );
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
    ]);
    final intentsBefore = await h.intents();
    final submissionsBefore = await h.submissions();
    h.clock.advance(const Duration(seconds: 30));
    h.api.onAllocate = (_) async {
      // As the real UploadsApi does: report to the gate, then rethrow.
      final e = ServerInstanceChangedException(
        boundInstanceId: 'inst-1',
        servedBy: 'inst-2',
      );
      h.gate.gate.reportDifferentInstance(h.gate.gate.verifiedConnection!, e);
      throw e;
    };

    await h.verify();
    h.timers.fire();
    await h.pump();

    expect(h.api.allocationCalls, hasLength(1));
    expect(await h.intents(), intentsBefore);
    expect(await h.submissions(), submissionsBefore);
  });

  test('an absent or cached uploads block starts no request; a live one '
      'does', () async {
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    h.feature = null;
    await h.verify();
    await h.pump();
    expect(h.api.calls, isEmpty);

    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 2)),
      fromCache: true,
    );
    h.timers.fire();
    await h.pump();
    expect(h.api.calls, isEmpty);

    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 2)),
      fromCache: false,
    );
    h.timers.fire();
    await h.pump();
    expect(h.api.allocationCalls, ['allocate u-1']);
  });

  test('offline sends nothing; back online the pass allocates', () async {
    h.offline = true;
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    expect(h.api.calls, isEmpty);

    h.offline = false;
    h.timers.fire();
    await h.pump();
    expect(h.api.allocationCalls, ['allocate u-1']);
  });

  test('intents written but the allocation never prepared (killed in '
      'between): the pass freezes the same body from the intents and sends '
      'it', () async {
    final store = UploadIntentStore(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    );
    await store.insertAll(h.token, [
      for (final (i, (name, len, sha)) in [
        ('a.flac', 3, 'aa' * 32),
        ('b.flac', 4, 'bb' * 32),
      ].indexed)
        NewUploadIntent(
          itemUuid: 'i-$i',
          batchUuid: 'b-9',
          selectionIndex: i,
          displayName: name,
          descriptor: UploadSourceDescriptor(
            path: '${h.dir.path}/$name',
            length: len,
            sha256: sha,
            mtimeMs: null,
          ),
        ),
    ], state: UploadIntentState.allocating);

    await h.verify();
    h.manager.start();
    await h.pump();

    expect(h.api.allocations, [
      '{"batch_uuid":"b-9","items":['
          '{"item_uuid":"i-0","filename":"a.flac","byte_length":3,'
          '"sha256":"${'aa' * 32}"},'
          '{"item_uuid":"i-1","filename":"b.flac","byte_length":4,'
          '"sha256":"${'bb' * 32}"}]}',
    ]);
    expect((await h.submissions()).single['state'], 'accepted');
  });

  test('killed after the run stored its intents and before it prepared the '
      'allocation: the pass prepares the body the run had stored, byte for '
      'byte', () async {
    h.offline = true;
    await h.verify();
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ]);
    await h.pump();
    expect(h.api.calls, isEmpty);
    final batchUuid = (await h.intents()).first['batch_uuid'] as String;
    final stored = await _frozenBody(h, batchUuid);
    expect(stored, isNotNull);
    // The kill: the intents are stored, the allocation was never prepared.
    await h.db.customStatement(
      'DELETE FROM durable_submissions WHERE operation_uuid = ?',
      [batchUuid],
    );

    h.offline = false;
    h.timers.fire();
    await h.pump();

    expect(h.api.allocations, [stored]);
    expect(await _frozenBody(h, batchUuid), stored);
  });

  test('a batch of a run stored in another order: the body lists its files '
      'by selection index, the same from the run as from the pass', () async {
    final store = UploadIntentStore(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    );
    final run = await h.runs.create(
      h.token,
      kind: 'files',
      label: 'Selected files',
      autoImport: false,
      filesFound: 3,
      bytesFound: 12,
    );
    final files = [
      (2, 'c.flac', 5, 'cc' * 32),
      (0, 'a.flac', 3, 'aa' * 32),
      (1, 'b.flac', 4, 'bb' * 32),
    ];
    await store.insertAll(h.token, [
      for (final (index, name, len, sha) in files)
        NewUploadIntent(
          itemUuid: 'i-$index',
          batchUuid: 'b-7',
          selectionIndex: index,
          displayName: name,
          descriptor: UploadSourceDescriptor(
            path: '${h.dir.path}/$name',
            length: len,
            sha256: sha,
            mtimeMs: null,
          ),
          runId: run.runId,
        ),
    ], state: UploadIntentState.allocating);
    final records = await store.forBinding(h.token);
    final shuffled = [records[2], records[0], records[1]];
    final expected =
        '{"batch_uuid":"b-7","items":['
        '{"item_uuid":"i-0","filename":"a.flac","byte_length":3,'
        '"sha256":"${'aa' * 32}"},'
        '{"item_uuid":"i-1","filename":"b.flac","byte_length":4,'
        '"sha256":"${'bb' * 32}"},'
        '{"item_uuid":"i-2","filename":"c.flac","byte_length":5,'
        '"sha256":"${'cc' * 32}"}]}';
    expect(allocationRequestOf(run, shuffled).toFrozenJson(), expected);
    expect(
      allocationRequestOf(null, shuffled).toFrozenJson(),
      expected,
      reason: 'nothing of a run goes into the body',
    );

    await h.verify();
    h.manager.start();
    await h.pump();

    expect(h.api.allocations, [expected]);
    expect(await _frozenBody(h, 'b-7'), expected);
  });
}
