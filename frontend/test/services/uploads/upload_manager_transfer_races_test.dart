// The transfer races, one group per race.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

/// A file whose bytes arrive only when the test lets them: the manager is
/// hashing it for as long as [gate] is open.
class _SlowSource extends FileUploadSource {
  _SlowSource(this.real, this.gate)
    : super(
        path: real.path,
        displayName: real.displayName,
        length: real.length,
        mtimeMs: real.mtimeMs,
      );

  final FileUploadSource real;
  final Completer<void> gate;

  /// Completed when its reading is first asked for.
  final reading = Completer<void>();

  @override
  Stream<List<int>> openRead() async* {
    if (!reading.isCompleted) reading.complete();
    await gate.future;
    yield* real.openRead();
  }

  @override
  Future<bool> unchangedSinceSelected() => real.unchangedSinceSelected();
}

/// A file's first step does not answer until the test lets it: a preparation
/// that was told to stop is still running.
class _HeldShortcut implements PreparationShortcut {
  final answer = Completer<({String sha256, int length})?>();
  int calls = 0;

  /// Completed at the first lookup.
  final entered = Completer<void>();

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) {
    calls++;
    if (!entered.isCompleted) entered.complete();
    return answer.future;
  }
}

AdvertisedFeature<UploadsFeature> _limits(int receives) => AdvertisedFeature(
  UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: receives)),
  fromCache: false,
);

void main() {
  late UploadHarness h;

  setUp(() async => h = await UploadHarness.create());
  tearDown(() => h.dispose());

  Future<Map<String, Object?>> row(String item) async =>
      (await h.intents()).firstWhere((r) => r['item_uuid'] == item);

  int count(String call) => h.api.calls.where((c) => c == call).length;

  test('#1 a cancel made while the allocation is in flight survives its '
      'answer: the file is cancelled on the server and never sent', () async {
    h.feature = _limits(1);
    final answer = Completer<AllocationResult>();
    final allocate = h.api.onAllocate;
    final allocating = Completer<void>();
    h.api.onAllocate = (body) async {
      if (!allocating.isCompleted) allocating.complete();
      await answer.future;
      return allocate(body);
    };
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await allocating.future;
    expect(h.api.calls, ['allocate u-1']);

    await h.manager.cancel('u-2');
    answer.complete(await allocate(h.api.allocations.single));
    await h.pump();

    expect(h.api.puts, isEmpty);
    expect(count('cancelItem u-2'), 1);
    expect((await row('u-2'))['last_state'], 'cancelled');
    expect(h.api.calls.length, lessThan(10), reason: '${h.api.calls}');
  });

  test('#1 a poll answer read before a cancel does not overwrite it', () async {
    await h.dispose();
    final visible = ValueNotifier(false);
    h = await UploadHarness.create(visible: visible);
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'validating', batchUuid: 'u-1');
    await h.pump();

    final page = Completer<UploadItemPage>();
    final listed = Completer<void>();
    h.api.onListItems = (batch, after) {
      if (!listed.isCompleted) listed.complete();
      return page.future;
    };
    visible.value = true; // requests a poll
    await listed.future;
    expect(h.api.calls.last, 'listItems u-1');

    h.api.onCancel = (item) async =>
        throw apiError(409, 'upload_item_not_cancellable', retryable: false);
    await h.manager.cancel('u-2');
    expect((await row('u-2'))['last_state'], UploadIntentState.cancelling);
    page.complete(
      UploadItemPage.fromJson({
        'items': [itemJson('u-2', batchUuid: 'u-1', state: 'review_ready')],
        'next_after': null,
      }),
    );
    await pumpEventQueue();
    // The poll's answer, read before the cancel, must not replace it.
    expect((await row('u-2'))['last_state'], UploadIntentState.cancelling);
  });

  test('#2 a lost answer for a file the server stored, then the source is '
      'deleted: the status settles it, no reselect', () async {
    h.feature = _limits(1);
    final a = await h.file('a.flac', 'abc');
    await h.verify();
    await h.manager.addFiles([a]);
    await h.pump();
    h.api.openPuts.single.fail(NetworkException('lost', attemptsMade: 1));
    await h.pump();
    h.deleteFile(a);
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'validating'));

    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();

    expect((await row('u-2'))['last_state'], 'validating');
    expect(h.api.puts, hasLength(1));
  });

  test('a file whose send was cut and whose upload the server then forgot '
      'ends expired, and its status is not asked again', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.fail(NetworkException('lost', attemptsMade: 1));
    await h.pump();
    expect((await row('u-2'))['last_error_code'], 'upload_interrupted');
    h.api.onGetItem = (item) async =>
        throw apiError(404, 'upload_item_not_found', retryable: false);
    final asked = count('getItem u-2');

    for (var pass = 0; pass < 2; pass++) {
      h.clock.advance(const Duration(minutes: 1));
      h.timers.fire();
      h.manager.request('again');
      await h.pump();
    }

    final r = await row('u-2');
    expect(r['last_state'], ServerItemState.expired);
    expect(r['last_error_code'], 'upload_batch_not_found');
    expect(count('getItem u-2') - asked, 1, reason: '${h.api.calls}');
    expect(h.api.puts, hasLength(1));
  });

  test('#3 a permanent refusal that leaves the item allocated ends in a '
      'local failure, with no request loop', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.fail(
      apiError(422, 'upload_length_mismatch', retryable: false),
    );
    await h.pump();
    await h.pump();

    final r = await row('u-2');
    expect(r['last_state'], 'failed');
    expect(r['last_error_code'], 'upload_length_mismatch');
    expect(count('getItem u-2'), lessThan(4), reason: '${h.api.calls}');
    expect(h.api.puts, hasLength(1));
  });

  test('#3 a refusal whose follow-up GET fails also ends in a local failure '
      'without a loop', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.onGetItem = (item) async =>
        throw apiError(404, 'upload_item_not_found', retryable: false);
    h.api.openPuts.single.fail(
      apiError(422, 'upload_digest_mismatch', retryable: false),
    );
    await h.pump();
    await h.pump();

    final r = await row('u-2');
    expect(r['last_state'], 'failed');
    expect(r['last_error_code'], 'upload_digest_mismatch');
    expect(count('getItem u-2'), lessThan(4), reason: '${h.api.calls}');
  });

  test(
    '#4 a success on the other slot does not cut a busy wait short',
    () async {
      h.feature = _limits(2);
      await h.verify();
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
      ]);
      await h.pump();
      // Two slots race to the wire: which PUT the fake sees first is not
      // the manager's to fix, so the busy file is whichever one answers busy.
      final [busy, other] = h.api.openPuts;
      busy.fail(
        apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 30),
      );
      await h.pump();
      other.complete();
      await h.pump();

      h.manager.request('appResume', bypassBackoff: true);
      await h.pump();
      expect(
        h.api.puts,
        hasLength(2),
        reason: 'no file is sent again before retry_after',
      );

      h.clock.advance(const Duration(seconds: 30));
      h.timers.fire();
      await h.pump();
      expect(h.api.puts, hasLength(3));
      expect(h.api.puts.last.itemUuid, busy.itemUuid);
    },
  );

  test('#5 a different-server answer to the pre-PUT status GET leaves the '
      'intent exactly as before the pass', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.fail(
      apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
    );
    await h.pump();
    final before = await row('u-2');
    expect(before['last_error_code'], 'upload_slots_busy');

    h.api.onGetItem = (item) async {
      final e = ServerInstanceChangedException(
        boundInstanceId: 'inst-1',
        servedBy: 'inst-2',
      );
      h.gate.gate.reportDifferentInstance(h.gate.gate.verifiedConnection!, e);
      throw e;
    };
    h.clock.advance(const Duration(seconds: 5));
    h.timers.fire();
    await h.pump();

    expect(count('getItem u-2'), greaterThanOrEqualTo(1));
    final after = await row('u-2');
    expect(after['last_state'], before['last_state']);
    expect(after['last_error_code'], before['last_error_code']);
    expect(after['transfer_operation_uuid'], before['transfer_operation_uuid']);
  });

  test(
    '#6 a different-server answer on one slot stops the other PUT',
    () async {
      h.feature = _limits(2);
      await h.verify();
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
      ]);
      await h.pump();
      final [a, b] = h.api.openPuts;
      final e = ServerInstanceChangedException(
        boundInstanceId: 'inst-1',
        servedBy: 'inst-2',
      );
      h.gate.gate.reportDifferentInstance(h.gate.gate.verifiedConnection!, e);
      a.fail(e);
      await h.pump();

      expect(b.aborted, isTrue);
    },
  );

  test('#7 quiesce waits for running transfers to settle; nothing is sent '
      'or written after it returns', () async {
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    final put = h.api.openPuts.single;
    put.onProgress!(1);
    expect(h.manager.progressOf('u-2').value, 1);
    // The aborted PUT's follow-up work must finish inside quiesce.
    await h.manager.quiesce();
    expect(
      h.manager.progress.value,
      isEmpty,
      reason: 'the transfer settled before quiesce returned',
    );
    final calls = h.api.calls.length;
    final rows = await h.intents();
    await h.pump();
    expect(put.aborted, isTrue);
    expect(h.api.calls.length, calls);
    expect(await h.intents(), rows);
  });

  test('a Cancel tapped while a reselected file is hashed wins: the row ends '
      'cancelled and no PUT is made', () async {
    h.feature = _limits(1);
    final a = await h.file('a.flac', 'abc');
    await h.manager.addFiles([a]);
    h.deleteFile(a);
    await h.verify();
    expect((await row('u-2'))['last_state'], UploadIntentState.needsReselect);

    h.writeFile(a, 'abc');
    final gate = Completer<void>();
    final back = await h.reopen(a);
    final slow = _SlowSource(back, gate);
    final reselect = h.manager.reselect('u-2', slow);
    await slow.reading.future;
    await h.manager.cancel('u-2');
    expect((await row('u-2'))['last_state'], UploadIntentState.cancelling);
    gate.complete();
    await reselect;
    await h.pump();

    expect((await row('u-2'))['last_state'], ServerItemState.cancelled);
    expect(h.api.puts, isEmpty);
    expect(h.api.openPuts, isEmpty);
  });

  test('a Cancel tapped while the answer to a refused review is read wins: '
      'the row ends cancelled, not what the server says', () async {
    await h.dispose();
    h = await UploadHarness.create(
      review: FakeReviewTransport(
        answer: (_, _) async =>
            throw apiError(409, 'review_stale', retryable: false),
      ),
    );
    h.feature = _limits(1);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'review_ready');
    await h.pump();
    final read = Completer<UploadItem>();
    final readAsked = Completer<void>();
    h.api.onGetItem = (item) {
      if (!readAsked.isCompleted) readAsked.complete();
      return read.future;
    };
    // The server's answer to the Cancel is held: the row is what the
    // refused review's follow-up read leaves of it.
    final cancelAnswer = Completer<UploadItem>();
    h.api.onCancel = (item) => cancelAnswer.future;

    final submit = h.manager.submitReviewAction(
      'u-2',
      ReviewActionKind.commit,
      reviewVersion: 1,
      body: {
        'base_review_version': 1,
        'edits': <String, Object?>{},
        'write_tags': false,
        'acknowledged_duplicates': {
          'library_tracks': <dynamic>[],
          'staged_items': <dynamic>[],
        },
      },
    );
    await readAsked.future;
    await h.manager.cancel('u-2');
    expect((await row('u-2'))['last_state'], UploadIntentState.cancelling);
    read.complete(UploadItem.fromJson(itemJson('u-2', state: 'review_ready')));
    await submit;
    await pumpEventQueue();

    expect((await row('u-2'))['last_state'], UploadIntentState.cancelling);
    cancelAnswer.complete(
      UploadItem.fromJson(itemJson('u-2', state: 'cancelled')),
    );
    await h.pump();
    expect((await row('u-2'))['last_state'], ServerItemState.cancelled);
  });

  test('a limit stop that lands while a run being cancelled waits for its '
      'preparation keeps its state', () async {
    final shortcut = _HeldShortcut();
    await h.manager.quiesce();
    h.shortcut = shortcut;
    h.manager = h.build();
    await h.verify();

    final adding = h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await shortcut.entered.future;
    expect(shortcut.calls, 1);
    final runId = (await h.runs.forBinding(h.token)).single.runId;

    final cancelling = h.manager.cancelRun(runId);
    await pumpEventQueue();
    await h.runs.update(h.token, runId, state: UploadRunState.stoppedAtLimit);
    shortcut.answer.complete(null);
    await cancelling;
    await adding;

    expect(
      (await h.runs.forBinding(h.token)).single.state,
      UploadRunState.stoppedAtLimit,
    );
  });
}
