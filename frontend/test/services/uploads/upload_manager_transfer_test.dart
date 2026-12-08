// Transfers (up to `limits.receives_per_device` transfer loops, unknown = one
// at a time, never unlimited; each loop waits out its own refusal while the
// others go on). Each content PUT goes through DurableSubmission (kind
// `upload_content`, a local transfer operation id stored on the intent) and is
// preceded by a GET of the item's status, so a file the server already holds is
// never sent again and a refusal that would only arrive after the whole body is
// avoided where the status already shows it. A transfer's end releases its slot
// whatever the answer.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_manager.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';
import 'controlled_transfer_fixture.dart';

AdvertisedFeature<UploadsFeature> _limits(int? receivesPerDevice) =>
    AdvertisedFeature(
      UploadsFeature(
        version: 1,
        limits: UploadLimits(receivesPerDevice: receivesPerDevice),
      ),
      fromCache: false,
    );

void main() {
  late UploadHarness h;

  setUp(() async => h = await UploadHarness.create());
  tearDown(() => h.dispose());

  Future<void> addThree() async {
    await h.verify();
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ]);
    await h.pump();
  }

  test('a third transfer waits for a slot and starts when one ends', () async {
    h.feature = _limits(2);
    await addThree();

    // Two slots race to the wire: the order between them is free; the
    // third file waits until one ends.
    expect({for (final p in h.api.openPuts) p.itemUuid}, {'u-2', 'u-3'});
    expect((await h.states())['u-4'], 'allocated');

    final first = h.api.openPuts.first;
    first.complete();
    await h.pump();

    expect({
      for (final p in h.api.openPuts) p.itemUuid,
    }, ({'u-2', 'u-3'}..remove(first.itemUuid))..add('u-4'));
    expect(h.api.puts, hasLength(3));
  });

  test('every PUT is preceded by a GET of that item, and carries the '
      'allocation digest and length', () async {
    h.feature = _limits(2);
    await addThree();
    h.api.openPuts.first.complete();
    await h.pump();

    for (final item in ['u-2', 'u-3', 'u-4']) {
      final put = h.api.calls.indexOf('putContent $item');
      expect(put, greaterThan(0));
      expect(h.api.calls.sublist(0, put), contains('getItem $item'));
    }
    final first = h.api.puts.firstWhere((p) => p.itemUuid == 'u-2');
    expect(first.expectedLength, 3);
    expect(
      first.expectedSha256,
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  for (final (receives, expected) in [(1, 1), (null, 1), (5, 3), (2, 2)]) {
    test('receives_per_device $receives → $expected at once', () async {
      h.feature = _limits(receives);
      await addThree();
      expect(h.api.openPuts, hasLength(expected));
    });
  }

  test('receives_per_device 4 with six files: four transfers at once, never '
      'five', () async {
    h.feature = _limits(4);
    await h.verify();
    await h.manager.addFiles([
      for (var i = 0; i < 6; i++) await h.file('f$i.flac', 'content-$i'),
    ]);
    await h.pump();
    expect(h.api.openPuts, hasLength(4));

    var most = h.api.openPuts.length;
    var ended = 0;
    while (h.api.openPuts.isNotEmpty) {
      h.api.openPuts.first.complete();
      ended++;
      await h.pump();
      most = max(most, h.api.openPuts.length);
    }
    expect(ended, 6);
    expect(h.api.puts, hasLength(6));
    expect(most, 4);
  });

  Future<List<Object?>> contentReceipts() async => [
    for (final r
        in await h.db
            .customSelect(
              "SELECT receipt_json FROM durable_submissions "
              "WHERE kind = 'upload_content' ORDER BY operation_uuid",
            )
            .get())
      jsonDecode(r.read<String>('receipt_json')),
  ];

  test('the stored receipt of a transfer keeps only the item id, state and '
      'review version', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'review_ready');
    await h.pump();

    expect(await contentReceipts(), [
      {'item_uuid': 'u-2', 'state': 'review_ready', 'review_version': 0},
    ]);
  });

  test(
    'a transfer the item status settles stores the same short receipt',
    () async {
      h.feature = _limits(1);
      h.api.onGetItem = (item) async => UploadItem.fromJson(
        itemJson(
          item,
          state: 'review_ready',
          receivedBytes: 3,
          error: {'code': 'some_code', 'message': 'a message from the server'},
        ),
      );
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await h.pump();

      expect(h.api.puts, isEmpty);
      expect(await contentReceipts(), [
        {'item_uuid': 'u-2', 'state': 'review_ready', 'review_version': 0},
      ]);
    },
  );

  test('a transfer whose receipt was stored in the earlier shape (the whole '
      'item) is still read', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'review_ready');
    await h.pump();
    // The row is put back as an earlier launch left it: sent as `allocated`
    // again, with the whole item as the stored receipt.
    await h.db.customStatement(
      "UPDATE durable_submissions SET receipt_json = ? "
      "WHERE kind = 'upload_content'",
      [
        jsonEncode(
          itemJson(
            'u-2',
            state: 'imported',
            reviewVersion: 1,
            error: {'code': 'some_code', 'message': 'a message'},
          ),
        ),
      ],
    );
    await h.db.customStatement(
      "UPDATE upload_intents SET last_state = 'allocated' "
      "WHERE item_uuid = 'u-2'",
    );
    final before = List.of(h.api.calls);

    h.manager.start();
    await h.pump();

    expect((await h.states())['u-2'], 'imported');
    expect(
      h.api.calls.where((c) => c.contains('u-2')),
      before.where((c) => c.contains('u-2')),
      reason: 'the stored answer is used: no status read, no second PUT',
    );
  });

  int putsOf(String item) =>
      h.api.calls.where((c) => c == 'putContent $item').length;

  test('a busy answer with Retry-After 5 delays that loop by 5 s and no '
      'other', () async {
    h.feature = _limits(2);
    await addThree();
    expect({for (final p in h.api.openPuts) p.itemUuid}, {'u-2', 'u-3'});

    h.api.openPuts
        .firstWhere((p) => p.itemUuid == 'u-2')
        .fail(
          apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
        );
    await h.pump();
    // The other loop is still sending; the refused file waits for its own.
    expect({for (final p in h.api.openPuts) p.itemUuid}, {'u-3'});

    // The other loop ends and takes the third file at once, with the
    // refused one still waiting.
    h.api.openPuts.single.complete();
    await h.pump();
    expect({for (final p in h.api.openPuts) p.itemUuid}, {'u-4'});
    expect(putsOf('u-2'), 1);

    h.clock.advance(const Duration(seconds: 4));
    h.timers.fire();
    await h.pump();
    expect(putsOf('u-2'), 1, reason: 'four seconds of five');

    h.clock.advance(const Duration(seconds: 1));
    h.timers.fire();
    await h.pump();
    expect(putsOf('u-2'), 2);
    expect({for (final p in h.api.openPuts) p.itemUuid}, {'u-4', 'u-2'});
  });

  test('four refused transfers with a server wait of 5 s are all sent again '
      'after 5 s', () async {
    h.feature = _limits(4);
    await h.verify();
    await h.manager.addFiles([
      for (var i = 0; i < 6; i++) await h.file('f$i.flac', 'content-$i'),
    ]);
    await h.pump();
    final refused = [for (final p in h.api.openPuts) p.itemUuid];
    expect(refused, hasLength(4));

    for (final item in refused) {
      h.api.openPuts
          .firstWhere((p) => p.itemUuid == item)
          .fail(
            apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
          );
      await h.pump();
    }
    for (final item in refused) {
      expect(putsOf(item), 1, reason: item);
    }

    h.clock.advance(const Duration(seconds: 5));
    h.timers.fire();
    await h.pump();
    for (final item in refused) {
      expect(putsOf(item), 2, reason: '$item waits only the server\'s 5 s');
    }
  });

  test('a withheld token is no refusal: the loop tries again at the next '
      'pass, with no wait', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    expect(putsOf('u-2'), 1);

    h.api.openPuts.single.fail(const TokenWithheldException());
    await h.pump();

    expect(
      putsOf('u-2'),
      2,
      reason: 'no clock was advanced and no timer fired',
    );
  });

  test('the manager is rebuilt while one loop waits: the other loops start, '
      'and the retried file meets its busy answer again and waits', () async {
    h.feature = _limits(3);
    await h.verify();
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ]);
    await h.pump();
    h.api.openPuts
        .firstWhere((p) => p.itemUuid == 'u-2')
        .fail(
          apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
        );
    await h.pump();
    expect({for (final p in h.api.openPuts) p.itemUuid}, {'u-3', 'u-4'});

    // The app dies; the new manager keeps no wait in memory.
    final api = FakeUploadsApi(gate: h.gate.gate)..onGetItem = h.api.onGetItem;
    h.api = api;
    h.manager = h.build();
    h.manager.start();
    await h.pump();
    expect({for (final p in api.openPuts) p.itemUuid}, {'u-2', 'u-3', 'u-4'});

    api.openPuts
        .firstWhere((p) => p.itemUuid == 'u-2')
        .fail(
          apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
        );
    await h.pump();
    expect({for (final p in api.openPuts) p.itemUuid}, {'u-3', 'u-4'});
    expect(putsOf('u-2'), 1);

    h.clock.advance(const Duration(seconds: 5));
    h.timers.fire();
    await h.pump();
    expect(putsOf('u-2'), 2);
  });

  test('a finished transfer stores the server state, its operation is '
      'accepted, and progress is reported while it runs', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();

    final put = h.api.openPuts.single;
    put.onProgress!(2);
    expect(h.manager.progressOf('u-2').value, 2);
    expect((await h.states())['u-2'], 'transferring');

    put.complete(state: 'validating');
    await h.pump();

    final row = (await h.intents()).single;
    expect(row['last_state'], 'validating');
    expect(row['last_error_code'], isNull);
    final op = row['transfer_operation_uuid'];
    expect(op, isNotNull);
    final sub = (await h.submissions()).firstWhere(
      (s) => s['operation_uuid'] == op,
    );
    expect(sub['kind'], 'upload_content');
    expect(sub['state'], 'accepted');
    expect(h.manager.progress.value, isEmpty);
    expect(h.manager.progressOf('u-2').value, isNull);
  });

  test("a chunk of one transfer notifies that item's progress only, not "
      "another item's nor the set of transferring items", () async {
    h.feature = _limits(2);
    await addThree();
    final first = h.api.openPuts.firstWhere((p) => p.itemUuid == 'u-2');
    final second = h.api.openPuts.firstWhere((p) => p.itemUuid == 'u-3');
    // The set of transferring items learns of each item with its first chunk.
    first.onProgress!(1);
    second.onProgress!(1);

    final ofFirst = <int?>[];
    final ofSecond = <int?>[];
    var setChanges = 0;
    h.manager
        .progressOf('u-2')
        .addListener(() => ofFirst.add(h.manager.progressOf('u-2').value));
    h.manager
        .progressOf('u-3')
        .addListener(() => ofSecond.add(h.manager.progressOf('u-3').value));
    h.manager.progress.addListener(() => setChanges++);

    first.onProgress!(2);
    first.onProgress!(3);

    expect(ofFirst, [2, 3]);
    expect(ofSecond, isEmpty);
    expect(setChanges, 0);
    expect(h.manager.progressOf('u-2').value, 3);
    expect(h.manager.progressOf('u-3').value, 1);
    expect(
      h.manager.progressOf('u-4').value,
      isNull,
      reason: 'an item that is not transferring is unknown, not 0',
    );
  });

  test('after 10 transfers ended with no listener left, the manager keeps '
      'no progress notifier for them', () async {
    final t = await ControlledTransfer.create(
      slots: 2,
      allocated: [for (var i = 0; i < 10; i++) 'i-$i'],
    );
    addTearDown(t.dispose);
    final puts = <FakePut>[];
    Completer<void>? putArrived;
    t.listenPuts((put) {
      puts.add(put);
      putArrived?.complete();
      putArrived = null;
    });
    // Each item's entry leaving the progress map, as its listener sees it.
    final removed = <String, Completer<void>>{};
    var listed = <String>{};
    void onProgress() {
      final now = t.manager.progress.value.keys.toSet();
      for (final id in listed.difference(now)) {
        removed[id]?.complete();
      }
      listed = now;
    }

    t.manager.progress.addListener(onProgress);
    addTearDown(() => t.manager.progress.removeListener(onProgress));
    t.manager.start();

    var ended = 0;
    for (var i = 0; i < 10; i++) {
      while (puts.length <= i) {
        await (putArrived = Completer<void>()).future;
      }
      final put = puts[i];
      put.onProgress!(1);
      final gone = (removed[put.itemUuid] = Completer<void>()).future;
      put.complete();
      await gone;
      ended++;
    }

    expect(ended, 10);
    expect(t.manager.progress.value, isEmpty);
    expect(t.manager.progressNotifierCount, 0);
  });

  test('a permanent refusal releases the slot and the item shows the '
      "server's state", () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
    ]);
    await h.pump();
    expect([for (final p in h.api.openPuts) p.itemUuid], ['u-2']);

    h.api.onGetItem = (item) async => UploadItem.fromJson(
      item == 'u-2'
          ? itemJson(
              item,
              state: 'failed',
              error: {'code': 'upload_digest_mismatch', 'retryable': false},
            )
          : itemJson(item),
    );
    h.api.openPuts.single.fail(
      apiError(422, 'upload_digest_mismatch', retryable: false),
    );
    await h.pump();

    final rows = {for (final r in await h.intents()) r['item_uuid']: r};
    expect(rows['u-2']!['last_state'], 'failed');
    expect(rows['u-2']!['last_error_code'], 'upload_digest_mismatch');
    expect([for (final p in h.api.openPuts) p.itemUuid], ['u-3']);
  });

  test('the server already holds the file: the status GET settles it and '
      'nothing is sent', () async {
    h.feature = _limits(1);
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'review_ready'));
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();

    expect(h.api.puts, isEmpty);
    expect((await h.states())['u-2'], 'review_ready');
  });

  test('a cancelled or expired item is never sent', () async {
    h.feature = _limits(1);
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'cancelled'));
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();

    expect(h.api.puts, isEmpty);
    expect((await h.states())['u-2'], 'cancelled');
  });

  test('a raised receives_per_device is used by the next pass', () async {
    h.feature = _limits(1);
    await addThree();
    expect(h.api.openPuts, hasLength(1));

    h.feature = _limits(2);
    h.manager.start();
    await h.pump();
    expect(h.api.openPuts, hasLength(2));
  });

  test('a transfer opens its source through the injected opener', () async {
    h.feature = _limits(1);
    final a = await h.file('a.flac', 'abc');
    await h.verify();
    await h.manager.addFiles([a]);
    await h.pump();
    expect(h.opened, [a.path]);
    expect(h.api.puts, hasLength(1));
  });

  test('a notifier a row still listened to at the end of its transfer, or '
      'asked for and never used, is released by the next dispatch once no one '
      'listens', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    final put = h.api.openPuts.single;
    void listener() {}
    h.manager.progressOf(put.itemUuid).addListener(listener);
    put.onProgress!(1);
    put.complete();
    await h.pump();
    // Asked for by a row of an item that never transfers, and not listened to.
    h.manager.progressOf('never-transferred');
    expect(h.manager.progressNotifierCount, 2);

    h.manager.progressOf(put.itemUuid).removeListener(listener);
    h.manager.start();
    await h.pump();
    expect(h.manager.progressNotifierCount, 0);
  });

  group('after the last byte is sent', () {
    late FakePut put;

    setUp(() async {
      h.feature = _limits(1);
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await h.pump();
      put = h.api.openPuts.single;
      put.onProgress!(3); // every byte of the file is out
    });

    test('a server that needs more than the stall time to store it is not '
        'called stalled: the row takes the answer', () async {
      h.clock.advance(const Duration(seconds: 90));
      h.timers.fire(UploadManager.stallCheckInterval);
      await h.pump();
      expect(put.aborted, isFalse);

      put.complete();
      await h.pump();
      final row = (await h.intents()).single;
      expect(row['last_state'], 'validating');
      expect(row['last_error_code'], isNot('upload_interrupted'));
    });

    test('no answer at all for the answer timeout aborts the send as '
        'stalled', () async {
      h.clock.advance(UploadManager.answerTimeout);
      h.timers.fire(UploadManager.stallCheckInterval);
      await h.pump();
      expect(put.aborted, isFalse, reason: 'only the answer timer ends it');

      h.timers.fire(UploadManager.answerTimeout);
      await h.pump();
      expect(put.aborted, isTrue);
      final row = (await h.intents()).single;
      expect(row['last_state'], 'allocated');
      expect(row['last_error_code'], 'upload_interrupted');
    });
  });
}
