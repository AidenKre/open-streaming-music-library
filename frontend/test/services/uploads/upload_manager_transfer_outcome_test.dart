// How a content PUT's answer settles the intent.
// - 503 `upload_slots_busy` (retryable, retry_after_s): the file waits for
//   the server ("Waiting for the server", never an error) and is not sent
//   again before the server's retry_after, paced by a BackoffSchedule.
// - Other retryable answers: back to `allocated` with the code, paced, then
//   sent again under the same operation id after the status GET.
// - A lost answer: the status is asked first; a file the server completed
//   is never sent again; one it never finished is sent under the same id.
// - A 401 waits (row not failed, nothing more sent in this scope).
// - Another server's answer: rows as they were before the send, nothing
//   more sent.
import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor;
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_polling.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';
import 'controlled_transfer_fixture.dart';

/// Makes the first write of the `upload_interrupted` code on an upload
/// intent fail, once.
class _FailInterruptedWrite extends QueryInterceptor {
  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (_armed &&
        statement.contains('"upload_intents"') &&
        args.contains('upload_interrupted')) {
      _armed = false;
      throw StateError('the write failed');
    }
    return executor.runUpdate(statement, args);
  }

  bool _armed = true;
}

void main() {
  late UploadHarness h;

  setUp(() async {
    h = await UploadHarness.create();
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await h.verify();
  });
  tearDown(() => h.dispose());

  Future<void> addOne() async {
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
  }

  Future<Map<String, Object?>> intent() async => (await h.intents()).single;

  Future<Map<String, Object?>> contentSubmission() async =>
      (await h.submissions()).firstWhere((s) => s['kind'] == 'upload_content');

  int puts() => h.api.puts.length;

  test('busy: the file waits for the server, is not sent again before '
      'retry_after, then goes out under the same operation id', () async {
    await addOne();
    final op = (await intent())['transfer_operation_uuid'];
    h.api.openPuts.single.fail(
      apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
    );
    await h.pump();

    final row = await intent();
    expect(row['last_state'], 'allocated');
    expect(row['last_error_code'], 'upload_slots_busy');
    expect((await contentSubmission())['state'], 'ambiguous');
    expect(puts(), 1);

    // Any request before the wait is over sends nothing.
    h.manager.start();
    await h.pump();
    expect(puts(), 1);
    final waits = [for (final t in h.timers.active) t.duration];
    expect(waits, isNotEmpty);
    expect(waits.every((d) => d >= const Duration(seconds: 5)), isTrue);

    h.clock.advance(const Duration(seconds: 5));
    h.timers.fire();
    await h.pump();

    expect(puts(), 2);
    expect((await intent())['transfer_operation_uuid'], op);
    expect(
      h.api.calls.where((c) => c == 'getItem u-2').length,
      greaterThanOrEqualTo(2),
    );
  });

  test('a busy answer whose Retry-After header is zero waits the transfer '
      'backoff, not zero', () async {
    await addOne();
    h.api.openPuts.single.fail(
      ApiException(
        503,
        jsonEncode({
          'detail': {
            'error': 'upload_slots_busy',
            'message': 'upload_slots_busy',
            'retryable': true,
          },
        }),
        headerRetryAfter: Duration.zero,
      ),
    );
    await h.pump();

    expect((await intent())['last_state'], 'allocated');
    expect(puts(), 1);

    // A request while the slot waits sends nothing.
    h.manager.start();
    await h.pump();
    expect(puts(), 1);
    final waits = [for (final t in h.timers.active) t.duration];
    expect(waits, isNotEmpty);
    expect(waits.every((d) => d > Duration.zero), isTrue, reason: '$waits');

    h.clock.advance(waits.reduce((a, b) => a > b ? a : b));
    h.timers.fire();
    await h.pump();

    expect(puts(), 2);
  });

  test(
    'a busy answer repeated waits at least retry_after every time',
    () async {
      await addOne();
      for (var round = 0; round < 3; round++) {
        h.api.openPuts.single.fail(
          apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 5),
        );
        await h.pump();
        final waits = [for (final t in h.timers.active) t.duration];
        expect(
          waits.every((d) => d >= const Duration(seconds: 5)),
          isTrue,
          reason: 'round $round: $waits',
        );
        h.clock.advance(waits.reduce((a, b) => a > b ? a : b));
        h.timers.fire();
        await h.pump();
      }
      expect(puts(), 4);
    },
  );

  test('a retryable refusal (507) is retried after a backoff under the same '
      'operation id', () async {
    await addOne();
    final op = (await intent())['transfer_operation_uuid'];
    h.api.openPuts.single.fail(
      apiError(507, 'insufficient_storage', retryable: true),
    );
    await h.pump();
    expect((await intent())['last_state'], 'allocated');
    expect((await intent())['last_error_code'], 'insufficient_storage');
    expect(puts(), 1);

    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();
    expect(puts(), 2);
    expect((await intent())['transfer_operation_uuid'], op);
  });

  test('a lost answer for a file the server completed: the status GET '
      'settles it and the file is not sent again', () async {
    await addOne();
    h.api.openPuts.single.fail(NetworkException('lost', attemptsMade: 1));
    await h.pump();
    expect((await contentSubmission())['state'], 'ambiguous');

    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'validating'));
    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();

    expect(puts(), 1);
    expect((await intent())['last_state'], 'validating');
    expect((await contentSubmission())['state'], 'accepted');
  });

  test('a lost answer for a file the server never finished: sent again '
      'under the same operation id after the status GET', () async {
    await addOne();
    final op = (await intent())['transfer_operation_uuid'];
    h.api.openPuts.single.fail(NetworkException('lost', attemptsMade: 1));
    await h.pump();

    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();

    expect(puts(), 2);
    expect((await intent())['transfer_operation_uuid'], op);
    final calls = h.api.calls;
    final second = calls.lastIndexOf('putContent u-2');
    expect(
      calls.sublist(calls.indexOf('putContent u-2') + 1, second),
      contains('getItem u-2'),
    );
  });

  // While a cut transfer waits out its backoff no byte moves; the row says it
  // was interrupted and will start again (the page's existing words for an
  // interrupted upload), not "Uploading".
  test('a dropped connection leaves the row reading interrupted, not '
      'uploading, until the resend', () async {
    await addOne();
    final op = (await intent())['transfer_operation_uuid'];
    h.api.openPuts.single.fail(NetworkException('lost', attemptsMade: 1));
    await h.pump();

    expect((await intent())['last_state'], 'allocated');
    expect((await intent())['last_error_code'], 'upload_interrupted');
    final row = overviewOfIntents(
      intents: await h.store.forBinding(h.token),
      progress: h.manager.progress.value,
      availability: UploadsAvailability.available,
    ).rows.single;
    expect(row.statusText, isNot('Uploading'));
    expect(row.statusText, 'Queued');
    expect(row.detailText, 'The upload was interrupted. It will start again.');
    expect(row.sending, isFalse);

    // The resend after the wait asks the status first, same operation id.
    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();
    expect(puts(), 2);
    expect((await intent())['transfer_operation_uuid'], op);
    expect((await intent())['last_state'], 'transferring');
  });

  test('another transfer of the item still running on the server (409, '
      'retryable): nothing is sent while it is receiving', () async {
    await addOne();
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'receiving'));
    h.api.openPuts.single.fail(
      apiError(409, 'upload_transfer_in_progress', retryable: true),
    );
    await h.pump();
    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();
    expect(puts(), 1);

    h.api.onGetItem = (item) async => UploadItem.fromJson(itemJson(item));
    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();
    expect(puts(), 2);
  });

  // A file the server still holds an earlier transfer of answers "in
  // progress" until the server lets it go. It must not keep the only send
  // slot: the next file goes out, and the held file is asked again later,
  // each time after a longer wait.
  test(
    'a file the server still holds lets the next file take its slot',
    () async {
      h.api.onGetItem = (item) async => UploadItem.fromJson(
        itemJson(item, state: item == 'u-2' ? 'receiving' : 'allocated'),
      );
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
      ]);
      await h.pump();
      int asks() => h.api.calls.where((c) => c == 'getItem u-2').length;
      Future<Map<String, Object?>> held() async =>
          (await h.intents()).firstWhere((r) => r['item_uuid'] == 'u-2');
      expect(asks(), 1);

      // Past the held file's first wait, short of a stalled send.
      h.clock.advance(const Duration(seconds: 10));
      h.timers.fire();
      await h.pump();
      // The second file is sending; the held one was not asked again first.
      expect([for (final p in h.api.openPuts) p.itemUuid], ['u-3']);
      expect(asks(), 1);
      expect((await held())['last_state'], 'allocated');

      h.api.openPuts.single.complete();
      await h.pump();
      for (var round = 0; round < 10 && asks() < 5; round++) {
        h.clock.advance(const Duration(minutes: 10));
        h.timers.fire();
        await h.pump();
      }
      expect(asks(), 5);
      expect([for (final p in h.api.puts) p.itemUuid], ['u-3']);
      expect((await held())['last_state'], 'allocated');

      // After five such answers it waits longer than 30 s ...
      h.clock.advance(const Duration(seconds: 30));
      h.timers.fire();
      await h.pump();
      expect(asks(), 5);

      // ... and it is still asked again.
      h.clock.advance(const Duration(minutes: 10));
      h.timers.fire();
      await h.pump();
      expect(asks(), 6);
    },
  );

  // A held file's wait is its own: it does not hold back the passes, so
  // the open Uploads page keeps reading the statuses at its own rhythm.
  group('a held file waiting for its own time', () {
    int asks() => h.api.calls.where((c) => c == 'getItem u-2').length;

    /// Brings the one file u-2 to its fifth such answer (a two-minute wait).
    Future<void> holdFiveTimes() async {
      h.api.onGetItem = (item) async =>
          UploadItem.fromJson(itemJson(item, state: 'receiving'));
      await addOne();
      for (var round = 0; round < 10 && asks() < 5; round++) {
        h.clock.advance(const Duration(minutes: 10));
        h.timers.fire();
        await h.pump();
      }
      expect(asks(), 5);
    }

    test('does not pause the visible poll, and is asked again when its '
        'time arrives', () async {
      await h.dispose();
      h = await UploadHarness.create(visible: ValueNotifier(true));
      h.feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
        fromCache: false,
      );
      await h.verify();
      await holdFiveTimes();
      int lists() => h.api.calls.where((c) => c.startsWith('list')).length;

      // A visible poll 5 s later still runs a pass; the file is not asked.
      h.clock.advance(UploadPolling.visibleInterval);
      final before = lists();
      h.timers.fire(UploadPolling.visibleInterval);
      await h.pump();
      expect(lists(), greaterThan(before));
      expect(asks(), 5);

      // Its time arrives: it is asked again without a poll.
      h.clock.advance(
        const Duration(minutes: 2) - UploadPolling.visibleInterval,
      );
      for (final t in h.timers.active) {
        if (t.duration != UploadPolling.visibleInterval) t.fire();
      }
      await h.pump();
      expect(asks(), 6);
    });

    test('its wait ends when the file is cancelled', () async {
      await holdFiveTimes();
      await h.manager.cancel('u-2');
      await h.pump();
      expect((await intent())['last_state'], 'cancelled');
      expect(
        [for (final r in await h.runs.forBinding(h.token)) r.state],
        ['done'],
      );
      // The hidden page's run poll ends at its next tick, which finds no
      // run active; nothing else waits.
      h.timers.fire(UploadPolling.hiddenInterval);
      await h.pump();
      expect([for (final t in h.timers.active) t.duration], isEmpty);
      expect(asks(), 5);
    });

    test('its wait ends on sign-out', () async {
      await holdFiveTimes();
      await h.manager.quiesce();
      await h.binding.rotate();
      expect(h.timers.active, isEmpty);
    });

    test('its wait ends when the manager is disposed', () async {
      await holdFiveTimes();
      await h.manager.quiesce();
      expect(h.timers.active, isEmpty);
    });
  });

  test(
    'a 401 is a wait: the row is not failed and nothing more is sent',
    () async {
      await addOne();
      h.api.openPuts.single.fail(
        apiError(401, 'auth_required', retryable: false),
      );
      await h.pump();

      final row = await intent();
      expect(row['last_state'], isNot(anyOf('failed', 'rejected')));
      expect(row['last_error_code'], 'upload_interrupted');
      h.clock.advance(const Duration(hours: 1));
      h.timers.fire();
      h.manager.start();
      await h.pump();
      expect(puts(), 1);
    },
  );

  test('a 401 parks the uploads even when the row write of the cut send '
      'fails: the next file is not allocated', () async {
    final fh = await UploadHarness.create(interceptor: _FailInterruptedWrite());
    addTearDown(fh.dispose);
    fh.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await fh.verify();

    await fh.manager.addFiles([await fh.file('a.flac', 'abc')]);
    await fh.pump();
    fh.api.openPuts.single.fail(
      apiError(401, 'auth_required', retryable: false),
    );
    await fh.pump();
    expect(fh.api.allocations, hasLength(1));

    await fh.manager.addFiles([await fh.file('b.flac', 'def')]);
    await fh.pump();

    expect(fh.api.allocations, hasLength(1));
  });

  test('a 401 cuts the send: the row reads interrupted, not uploading, '
      'until the sign-in is back and the file restarts', () async {
    await addOne();
    h.api.openPuts.single.fail(
      apiError(401, 'auth_required', retryable: false),
    );
    await h.pump();

    expect((await intent())['last_state'], 'allocated');
    expect((await intent())['last_error_code'], 'upload_interrupted');
    final row = overviewOfIntents(
      intents: await h.store.forBinding(h.token),
      progress: h.manager.progress.value,
      availability: UploadsAvailability.available,
    ).rows.single;
    expect(row.statusText, isNot('Uploading'));
    expect(row.detailText, 'The upload was interrupted. It will start again.');
    expect(row.sending, isFalse);
  });

  test('an answer from another server leaves both rows as they were before '
      'the send, and nothing more is sent', () async {
    await addOne();
    final intentBefore = await intent();
    final opBefore = await contentSubmission();
    expect(opBefore['state'], 'sent');
    final e = ServerInstanceChangedException(
      boundInstanceId: 'inst-1',
      servedBy: 'inst-2',
    );
    h.gate.gate.reportDifferentInstance(h.gate.gate.verifiedConnection!, e);
    h.clock.advance(const Duration(seconds: 3));
    h.api.openPuts.single.fail(e);
    await h.pump();

    expect(await intent(), intentBefore);
    final after = await contentSubmission();
    // The row as it was before the send (prepared, not 'sent').
    expect(after['state'], 'prepared');
    h.clock.advance(const Duration(hours: 1));
    h.timers.fire();
    await h.pump();
    expect(puts(), 1);
  });

  // An error none of the answers above explains (here the status GET's item
  // cannot be read) ends the detached transfer with an exception. The next
  // attempt waits for the transfer backoff like any other failed send; it never
  // starts again at once.
  test('U31-B-01 an unexpected transfer error waits for the backoff before '
      'the next attempt', () async {
    final t = await ControlledTransfer.create(slots: 1, allocated: ['u-2']);
    addTearDown(t.dispose);
    final firstPut = Completer<FakePut>();
    t.listenPuts((put) {
      if (!firstPut.isCompleted) firstPut.complete(put);
    });
    // From the lost answer on: each new timer, and 'read' for each status
    // read, in the order they happen.
    final events = <Object>[];
    Completer<void>? event;
    void note(Object e) {
      events.add(e);
      event?.complete();
      event = null;
    }

    Future<void> untilEvents(int n) async {
      while (events.length < n) {
        await (event = Completer<void>()).future;
      }
    }

    t.manager.start();
    final lost = await firstPut.future;
    t.listenTimers(note);
    lost.fail(NetworkException('lost', attemptsMade: 1));
    await untilEvents(1);
    final retry = events.single as ManualTimer;
    // The first five reads fail (then the item reads as allocated), so an
    // unpaced loop ends instead of hanging the test.
    var bad = 5;
    // The first send read the status once before the override.
    final before = t.api.calls.where((c) => c == 'getItem u-2').length;
    t.api.onGetItem = (item) async {
      note('read');
      if (bad-- > 0) throw const FormatException('bad item');
      return UploadItem.fromJson(itemJson(item));
    };
    t.clock.advance(retry.duration);
    retry.fire();
    // The bad answer's read, then a wait before any other read.
    await untilEvents(3);
    expect(events[1], 'read');
    expect(
      events[2],
      isA<ManualTimer>(),
      reason: 'the status was read again before a wait: $events',
    );
    int gets() => t.api.calls.where((c) => c == 'getItem u-2').length - before;
    expect(gets(), 1);
    expect(t.api.puts.length, 1);
    final wait = events[2] as ManualTimer;
    final waits = [wait.duration];
    expect(waits, isNotEmpty);
    expect(waits.every((d) => d > Duration.zero), isTrue, reason: '$waits');

    // Once the wait is over: one more attempt, and again a wait after it.
    t.clock.advance(wait.duration);
    wait.fire();
    await untilEvents(5);
    expect(events[3], 'read');
    expect(
      events[4],
      isA<ManualTimer>(),
      reason: 'the status was read again before a wait: $events',
    );
    expect(gets(), 2);
    expect([for (final t in t.timers.active) t.duration], isNotEmpty);
  });

  test('a success resets the transfer backoff', () async {
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
    ]);
    await h.pump();
    h.api.openPuts.single.fail(
      apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 1),
    );
    await h.pump();
    h.clock.advance(const Duration(seconds: 1));
    h.timers.fire();
    await h.pump();
    h.api.openPuts.single.complete();
    await h.pump();
    // The next file starts at once: no wait left from the busy answer.
    expect([for (final p in h.api.openPuts) p.itemUuid], ['u-3']);
  });

  // A file allocated before the limit was lowered is refused at its content
  // request; the server leaves the item `allocated`, so the app cancels it
  // once and its row ends failed.
  group('a 413 at the content request', () {
    Future<void> addTwo() async {
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
      ]);
      await h.pump();
    }

    Future<Map<String, Object?>> row(String itemUuid) async =>
        (await h.intents()).firstWhere((r) => r['item_uuid'] == itemUuid);

    int cancels() => h.api.calls.where((c) => c == 'cancelItem u-2').length;

    test(
      'storage_limit_exceeded: failed, not retryable, one cancel, the '
      'next file starts, and the run counts it as not sent for the limit',
      () async {
        await addTwo();
        h.api.openPuts.single.fail(
          apiError(413, 'storage_limit_exceeded', retryable: false),
        );
        await h.pump();

        final failed = await row('u-2');
        expect(failed['last_state'], 'failed');
        expect(failed['last_error_code'], 'storage_limit_exceeded');
        expect(cancels(), 1);
        final overview = overviewOfIntents(
          intents: await h.store.forBinding(h.token),
          progress: h.manager.progress.value,
          availability: UploadsAvailability.available,
        );
        expect(
          overview.rows.firstWhere((r) => r.itemUuid == 'u-2').offersRetry,
          isFalse,
        );
        expect([for (final p in h.api.openPuts) p.itemUuid], ['u-3']);
        final run = (await h.runs.forBinding(h.token)).single;
        expect(run.notSentLimit, 1);

        // The cancel's answer does not change the row, and nothing is cancelled
        // twice.
        h.manager.start();
        await h.pump();
        expect((await row('u-2'))['last_state'], 'failed');
        expect(cancels(), 1);
      },
    );

    test('the cancel answering with any state leaves the row failed', () async {
      h.api.onCancel = (item) async =>
          UploadItem.fromJson(itemJson(item, state: 'committing'));
      await addTwo();
      h.api.openPuts.single.fail(
        apiError(413, 'storage_limit_exceeded', retryable: false),
      );
      await h.pump();
      expect((await row('u-2'))['last_state'], 'failed');
      expect((await row('u-2'))['last_error_code'], 'storage_limit_exceeded');
      expect(cancels(), 1);
    });

    test('a cancel request that fails is ignored: no retry, the row stays '
        'failed', () async {
      h.api.onCancel = (item) async =>
          throw apiError(409, 'item_not_cancellable', retryable: false);
      await addTwo();
      h.api.openPuts.single.fail(
        apiError(413, 'storage_limit_exceeded', retryable: false),
      );
      await h.pump();
      h.clock.advance(const Duration(minutes: 1));
      h.timers.fire();
      h.manager.start();
      await h.pump();
      expect((await row('u-2'))['last_state'], 'failed');
      expect(cancels(), 1);
      expect((await h.runs.forBinding(h.token)).single.notSentLimit, 1);
    });

    test('upload_too_large with the item left allocated: failed, not '
        'retryable, one cancel, and not counted as over the limit', () async {
      await addTwo();
      h.api.openPuts.single.fail(
        apiError(413, 'upload_too_large', retryable: false),
      );
      await h.pump();

      final failed = await row('u-2');
      expect(failed['last_state'], 'failed');
      expect(failed['last_error_code'], 'upload_too_large');
      expect(cancels(), 1);
      final overview = overviewOfIntents(
        intents: await h.store.forBinding(h.token),
        progress: h.manager.progress.value,
        availability: UploadsAvailability.available,
      );
      expect(
        overview.rows.firstWhere((r) => r.itemUuid == 'u-2').offersRetry,
        isFalse,
      );
      expect([for (final p in h.api.openPuts) p.itemUuid], ['u-3']);
      expect((await h.runs.forBinding(h.token)).single.notSentLimit, isNull);
    });
  });

  test('a file the server may not write is failed, cancelled once and never '
      'sent again', () async {
    await addOne();
    h.api.openPuts.single.fail(
      apiError(500, 'permission_refused', retryable: false),
    );
    await h.pump();
    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    h.manager.start();
    await h.pump();
    expect((await intent())['last_state'], 'failed');
    expect((await intent())['last_error_code'], 'permission_refused');
    expect(h.api.calls.where((c) => c == 'cancelItem u-2').length, 1);
    expect(puts(), 1);
  });
}
