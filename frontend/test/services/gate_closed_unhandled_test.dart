// Closing the binding gate leaves no unhandled error, for every kind of work
// that waits at it.
//
// The gate errors every pending waiter with a `BindingGateClosedException`
// when it is disposed (a Reset, a disconnect), and a waiter whose future
// nobody handles ends in the zone. Each test below starts one kind of waiting
// work as the app starts it (most of it dropped, not awaited), waits until the
// gate holds a waiter, closes the gate (alone, and as the session's scope is
// disposed) and asserts that the zone the work ran in collected no error at
// all.
//
// The gate never verifies: its probe never answers and its timers never fire.
import 'dart:async';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/api/gated_send.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/api/server_identity_api.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:frontend/services/operations/gate_wait.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:frontend/ui/manage_library/deletion_review_controller.dart';
import 'package:frontend/ui/preview_controller.dart';
import 'package:frontend/ui/selection/track_selection_controller.dart';
import 'package:frontend/ui/uploads/upload_review_controller.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/delete_jobs_harness.dart';
import '../helpers/duplicate_fixtures.dart';
import '../helpers/fake_uploads_api.dart' show FakeUploadsApi, itemJson;
import '../helpers/run_once_track_sync.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';
import '../helpers/upload_intent_record.dart';
import '../helpers/upload_manager_harness.dart';
import '../ui/duplicates/duplicates_test_support.dart';
import '../ui/fake_uploads_controls.dart';

class _NoTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => false;
  @override
  int get tick => 0;
}

/// A gate that never verifies, and tells when it holds a waiter.
class _WatchedGate extends ServerBindingGate {
  _WatchedGate(AppDatabase db)
    : super(
        repository: ServerBindingRepository(db),
        signedInUserId: testUserId,
        probe: ({required String baseUrl, required bool reportOffline}) =>
            Completer<ServerIdentity>().future,
        backoff: BackoffSchedule(jitter: 0),
        timer: (_, _) => _NoTimer(),
      );

  final _waiter = Completer<void>();

  /// Completes once some work waits at this gate.
  Future<void> get waiterPresent => _waiter.future;

  @override
  Future<String> awaitVerified() {
    final wait = super.awaitVerified();
    if (!_waiter.isCompleted) _waiter.complete();
    return wait;
  }
}

/// How the gate is closed: by itself, or with the session's scope (the
/// gate's provider disposes it, as `main.dart` replaces the scope).
enum _Close { gate, scope }

String _closed(_Close close) => switch (close) {
  _Close.gate => 'the gate is disposed',
  _Close.scope => 'the scope is disposed',
};

/// Runs [body] in a zone that collects every error nothing handled, and
/// returns them; a failure of [body] itself is rethrown.
Future<List<Object>> _unhandled(Future<void> Function() body) async {
  final errors = <Object>[];
  final done = Completer<void>();
  runZonedGuarded(() {
    unawaited(body().then((_) => done.complete(), onError: done.completeError));
  }, (e, _) => errors.add(e));
  await done.future;
  return errors;
}

/// Completes after every microtask already queued has run: the errors the
/// close handed to the waiters have all arrived (a timer event runs only
/// once the microtask queue is empty).
Future<void> _afterQueuedWork() => Future<void>(() {});

/// A scope over [db] whose binding gate is a [_WatchedGate], disposed with
/// the scope as the app's own gate provider does.
ProviderContainer _scope(AppDatabase db, {List<Override> extra = const []}) {
  final api = testApiClient(
    'http://test',
    MockClient((_) async => fail('nothing is sent before the check passes')),
  );
  return ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(db),
      apiClientProvider.overrideWithValue(api),
      tracksApiProvider.overrideWithValue(TracksApi(api: api)),
      offlineModeProvider.overrideWith(() => TestOffline(false)),
      serverBindingGateProvider.overrideWith((ref) {
        final gate = _WatchedGate(db);
        ref.onDispose(gate.dispose);
        return gate;
      }),
      ...extra,
    ],
  );
}

class _NetworkedMember implements RecoverableService {
  int recovered = 0;
  @override
  bool get requiresBinding => true;
  @override
  int get recoveryPriority => 0;
  @override
  Set<RecoveryTrigger> get triggers => RecoveryTrigger.values.toSet();
  @override
  Future<void> recover(RecoveryTrigger trigger) async => recovered++;
}

UploadItem _reviewItem(String uuid, int index) => UploadItem.fromJson({
  ...itemJson(
    uuid,
    filename: '$uuid.flac',
    selectionIndex: index,
    state: 'review_ready',
    expectedBytes: 3,
    receivedBytes: 3,
    reviewVersion: 1,
  ),
  'tag_write_supported': true,
  'detected_metadata': {
    'v': 1,
    'tags': {'title': 'Title of $uuid', 'artist': null},
  },
});

/// The review model; its server read of an item waits at the gate without
/// a limit, as `UploadReview.item` does through the uploads transport. A
/// test may hand it other items, another read, or the answers of the
/// actions the controller sends.
class _Review implements UploadReview {
  _Review(
    this.gate, {
    this.items,
    this.onItem,
    this.onBackToReview,
    this.onConfirm,
  });
  final ServerBindingGate gate;
  final List<UploadItem>? items;
  final Future<UploadItem> Function(String itemUuid)? onItem;
  final Future<RetryOutcome> Function(String itemUuid)? onBackToReview;
  final Future<void> Function()? onConfirm;

  @override
  Future<List<UploadItem>> snapshot(
    String batchUuid, {
    Set<String> keep = const {},
  }) async => items ?? [_reviewItem('a', 0), _reviewItem('b', 1)];

  @override
  Future<UploadItem> item(String itemUuid) =>
      onItem?.call(itemUuid) ??
      gate.awaitVerified().then((_) => _reviewItem(itemUuid, 0));

  @override
  Future<MetadataEdit> draftOf(String itemUuid) async =>
      const MetadataEdit.empty();

  @override
  Set<DuplicateGroup> chosenDuplicates(UploadItem item) => const {};

  @override
  Future<RetryOutcome> backToReview(String itemUuid) =>
      onBackToReview!(itemUuid);

  @override
  Future<void> confirm(
    UploadItem item,
    MetadataEdit edits, {
    required bool writeTags,
  }) => onConfirm!();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Preview implements PreviewControls {
  @override
  Future<void> playStaged(String itemUuid) async {}
  @override
  Future<void> playLibraryTrack(String trackUuid) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> close() async {}
}

/// Verifies [gate]'s connection: its probe is answered as soon as it is
/// asked.
Future<void> _verified(ControlledGate gate, String instanceId) async {
  final verifying = gate.gate.states.firstWhere((s) => s is BindingVerifying);
  final connected = gate.gate.startConnection('http://test');
  await verifying;
  gate.respond(instanceId);
  await connected;
}

UploadItem _conflictItem(String uuid) => UploadItem.fromJson({
  ...itemJson(
    uuid,
    filename: '$uuid.flac',
    state: 'duplicate_conflict',
    expectedBytes: 3,
    receivedBytes: 3,
    reviewVersion: 1,
  ),
  'tag_write_supported': true,
});

/// A scope for the review controller over [review]; [intents] is the batch's
/// local intent list.
ProviderContainer _reviewScope(
  _Review review, {
  Stream<List<UploadIntentRecord>> intents = const Stream.empty(),
}) => ProviderContainer(
  overrides: [
    serverBlockedProvider.overrideWith((ref) => ServerBlockedReason.none),
    uploadReviewProvider.overrideWithValue(review),
    appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
    previewControlsProvider.overrideWithValue(_Preview()),
    uploadReviewIntentsProvider.overrideWithValue((_) => intents),
    uploadsOverviewProvider.overrideWith(
      (ref) => fakeUploadsOverview(const []),
    ),
    libraryTrackProvider.overrideWith(
      (ref, uuid) => const Stream<TrackUI?>.empty(),
    ),
  ],
);

/// The upload manager as the usage figures see it: it has no batches.
class _NoBatches implements UploadManager {
  final _batches = ValueNotifier<Map<String, UploadBatch>>(const {});
  @override
  ValueListenable<Map<String, UploadBatch>> get batches => _batches;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The upload manager as the Uploads page's Retry sees it: its server read
/// waits at the gate.
class _RetryManager implements UploadManager {
  _RetryManager(this.gate);
  final ServerBindingGate gate;
  @override
  Future<RetryOutcome> retry(String itemUuid) =>
      gate.awaitVerified().then((_) => RetryOutcome.accepted);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The usage provider without the route.
class _NoUsage extends UploadUsageNotifier {
  @override
  UploadUsage? build() => null;
  @override
  Future<void> refresh() async {}
}

DeletionJobSummaryDto _unfinishedJob(String op) => DeletionJobSummaryDto(
  operationUuid: op,
  createdAt: 1,
  status: 'pending',
  itemCount: 1,
  stateCounts: const {'pending': 1},
);

void main() {
  // Each test opens its own database in its own zone.
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('a send that waits for the check without a limit', () {
    test(
      'without an abort trigger: only its caller gets the closed gate',
      () async {
        final errors = await _unhandled(() async {
          final db = AppDatabase(memoryExecutor());
          final gate = _WatchedGate(db);
          var sent = 0;
          final send = sendWhenVerified(
            gate,
            () async => ++sent,
            wait: BindingWait.untilVerified,
          );
          await gate.waiterPresent;
          gate.dispose();
          await expectLater(send, throwsA(isA<BindingGateClosedException>()));
          await _afterQueuedWork();
          expect(sent, 0);
          await db.close();
        });
        expect(errors, isEmpty);
      },
    );

    test('with an abort trigger that has not fired: only its caller gets the '
        'closed gate', () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final send = sendWhenVerified(
          gate,
          () async => 1,
          wait: BindingWait.untilVerified,
          abortTrigger: Completer<void>().future,
          abortError: StateError('aborted'),
        );
        await gate.waiterPresent;
        gate.dispose();
        await expectLater(send, throwsA(isA<BindingGateClosedException>()));
        await _afterQueuedWork();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test('with an abort trigger that fired first: the later close is '
        'handled', () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final abort = Completer<void>();
        final send = sendWhenVerified(
          gate,
          () async => 1,
          wait: BindingWait.untilVerified,
          abortTrigger: abort.future,
          abortError: StateError('aborted'),
        );
        await gate.waiterPresent;
        abort.complete();
        await expectLater(send, throwsA(isA<StateError>()));
        gate.dispose();
        await _afterQueuedWork();
        await db.close();
      });
      expect(errors, isEmpty);
    });
  });

  test('a library page armed to reload when the check passes: the close '
      'runs nothing', () async {
    final errors = await _unhandled(() async {
      final db = AppDatabase(memoryExecutor());
      final gate = _WatchedGate(db);
      final api = LibraryToolsApi(
        api: testApiClient(
          'http://test',
          MockClient((_) async => fail('nothing is sent')),
        ),
        gate: gate,
      );
      var reloaded = 0;
      ReloadWhenVerified(
        whenVerified: api.whenVerified,
        onVerified: () => reloaded++,
      ).arm();
      await gate.waiterPresent;
      gate.dispose();
      await _afterQueuedWork();
      expect(reloaded, 0);
      await db.close();
    });
    expect(errors, isEmpty);
  });

  group("a manager's wait for the check", () {
    test(
      'closed while waiting: only its caller gets the closed gate',
      () async {
        final errors = await _unhandled(() async {
          final db = AppDatabase(memoryExecutor());
          final gate = _WatchedGate(db);
          final wait = GateWait(gate: gate, closing: Completer<void>().future);
          final token = wait.token();
          await gate.waiterPresent;
          gate.dispose();
          await expectLater(token, throwsA(isA<BindingGateClosedException>()));
          await _afterQueuedWork();
          await db.close();
        });
        expect(errors, isEmpty);
      },
    );

    test('ended by its closing first: the later close is handled', () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final closing = Completer<void>();
        final wait = GateWait(gate: gate, closing: closing.future);
        final token = wait.token();
        await gate.waiterPresent;
        closing.complete();
        expect(await token, isNull);
        gate.dispose();
        await _afterQueuedWork();
        await db.close();
      });
      expect(errors, isEmpty);
    });
  });

  // Only this order: when the manager is stopped first, another waiter of
  // the harness holds the same wait, so no hand mutation of the manager's
  // handlers could make that order fail (the deletion manager's tests below
  // cover it).
  test('the upload manager with a pass waiting for the check: the gate is '
      'disposed, then the manager stopped', () async {
    final errors = await _unhandled(() async {
      final h = await UploadHarness.create();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      h.manager.start();
      await h.manager.idle(); // completes when the pass waits
      h.gate.dispose();
      await h.manager.idle();
      await h.manager.quiesce();
      await _afterQueuedWork();
      expect(h.api.calls, isEmpty);
      await h.dispose();
    });
    expect(errors, isEmpty);
  });

  group('the deletion manager with a pass waiting for the check', () {
    for (final quiesceFirst in [false, true]) {
      final order = quiesceFirst
          ? 'the manager is stopped, then the gate disposed'
          : 'the gate is disposed, then the manager stopped';
      test(order, () async {
        final errors = await _unhandled(() async {
          final h = await DeleteJobsHarness.create();
          h.manager.follow('op-x');
          await h.manager.idle(); // completes when the pass waits
          if (quiesceFirst) await h.manager.quiesce();
          h.gate.dispose();
          await h.manager.idle();
          await h.manager.quiesce();
          await _afterQueuedWork();
          expect(h.api.calls, isEmpty);
          await h.dispose();
        });
        expect(errors, isEmpty);
      });
    }
  });

  for (final close in _Close.values) {
    group('closed while waiting, when ${_closed(close)}:', () {
      test('a flush of the edit outbox', () async {
        final errors = await _unhandled(() async {
          final db = AppDatabase(memoryExecutor());
          await seedTestBinding(db);
          final c = _scope(db);
          final gate = c.read(serverBindingGateProvider) as _WatchedGate;
          unawaited(c.read(editOutboxProvider).flush());
          await gate.waiterPresent;
          close == _Close.gate ? gate.dispose() : c.dispose();
          await _afterQueuedWork();
          c.dispose();
          await db.close();
        });
        expect(errors, isEmpty);
      });

      test('a catalog sync run', () async {
        final errors = await _unhandled(() async {
          final db = AppDatabase(memoryExecutor());
          await seedTestBinding(db);
          final c = _scope(db);
          final gate = c.read(serverBindingGateProvider) as _WatchedGate;
          await c.read(trackSyncProvider.future);
          unawaited(c.read(trackSyncProvider.notifier).sync());
          await gate.waiterPresent;
          close == _Close.gate ? gate.dispose() : c.dispose();
          await _afterQueuedWork();
          c.dispose();
          await db.close();
        });
        expect(errors, isEmpty);
      });

      test('a recovery run for an app resume', () async {
        final member = _NetworkedMember();
        final errors = await _unhandled(() async {
          final db = AppDatabase(memoryExecutor());
          await seedTestBinding(db);
          final c = _scope(
            db,
            extra: [
              recoverablesProvider.overrideWithValue([member]),
            ],
          );
          final gate = c.read(serverBindingGateProvider) as _WatchedGate;
          unawaited(
            c.read(recoveryServiceProvider).runFor(RecoveryTrigger.appResume),
          );
          await gate.waiterPresent;
          close == _Close.gate ? gate.dispose() : c.dispose();
          await _afterQueuedWork();
          c.dispose();
          await db.close();
        });
        expect(errors, isEmpty);
        expect(member.recovered, 0);
      });

      test("the review page's read of an item", () async {
        final errors = await _unhandled(() async {
          final db = AppDatabase(memoryExecutor());
          final gate = _WatchedGate(db);
          final c = ProviderContainer(
            overrides: [
              serverBlockedProvider.overrideWith(
                (ref) => ServerBlockedReason.none,
              ),
              uploadReviewProvider.overrideWithValue(_Review(gate)),
              appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
              previewControlsProvider.overrideWithValue(_Preview()),
              uploadReviewIntentsProvider.overrideWithValue(
                (_) => const Stream<List<UploadIntentRecord>>.empty(),
              ),
              uploadsOverviewProvider.overrideWith(
                (ref) => fakeUploadsOverview(const []),
              ),
              libraryTrackProvider.overrideWith(
                (ref, uuid) => const Stream<TrackUI?>.empty(),
              ),
            ],
          );
          final review = c.read(uploadReviewControllerFactoryProvider)();
          await review.start('b-1');
          // Moving to the next item reads it from the server, not awaited.
          await review.next();
          await gate.waiterPresent;
          if (close == _Close.scope) {
            review.dispose();
            c.dispose();
          }
          gate.dispose();
          await _afterQueuedWork();
          if (close == _Close.gate) {
            review.dispose();
            c.dispose();
          }
          await db.close();
        });
        expect(errors, isEmpty);
      });

      test('a duplicates pair set aside', () async {
        final errors = await _unhandled(() async {
          final db = AppDatabase(memoryExecutor());
          final gate = _WatchedGate(db);
          final h = DupHarness();
          h.pages['open']![null] = dupPage([dupPair('a1', 'b1')]);
          h.api.onDismissPair = (a, b) =>
              gate.awaitVerified().then((_) => dupStatus(a, b, 'dismissed'));
          final dup = await h.open();
          expect(dup.setAside(dup.pairs.first), isTrue);
          await gate.waiterPresent;
          if (close == _Close.scope) h.dispose();
          gate.dispose();
          await _afterQueuedWork();
          if (close == _Close.gate) h.dispose();
          await db.close();
        });
        expect(errors, isEmpty);
      });
    });
  }

  group('more work that waits at the gate ends handled when the gate is '
      'disposed:', () {
    test('the usage read of the Uploads page', () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final api = FakeUploadsApi()
          ..onUsage = () => gate.awaitVerified().then(
            (_) => UploadUsage(
              libraryBytes: 1,
              librarySizesUnknown: 0,
              waitingBytes: 0,
              waitingToCheck: 0,
              limit: const SizeLimitNone(),
            ),
          );
        final c = ProviderContainer(
          overrides: [
            uploadsApiProvider.overrideWithValue(api),
            uploadManagerProvider.overrideWithValue(_NoBatches()),
            uploadStateCountsProvider.overrideWith(
              (ref) => const Stream.empty(),
            ),
          ],
        );
        final sub = c.listen(uploadUsageProvider, (_, _) {});
        unawaited(c.read(uploadUsageProvider.notifier).refresh());
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        expect(c.read(uploadUsageProvider), isNull);
        sub.close();
        c.dispose();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test("the review page's read after Back to review", () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final c = _reviewScope(
          _Review(
            gate,
            items: [_conflictItem('a')],
            onBackToReview: (_) async => RetryOutcome.accepted,
          ),
        );
        final review = c.read(uploadReviewControllerFactoryProvider)();
        await review.start('b-1');
        expect(review.current?.canBackToReview, isTrue);
        // The read that follows an accepted retry is not awaited.
        await review.backToReview();
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        review.dispose();
        c.dispose();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test("the review page's read after an item changed state", () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final intents = StreamController<List<UploadIntentRecord>>();
        final c = _reviewScope(_Review(gate), intents: intents.stream);
        final review = c.read(uploadReviewControllerFactoryProvider)();
        await review.start('b-1');
        intents.add([intentRecord('a', state: 'committing')]);
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        review.dispose();
        c.dispose();
        await intents.close();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test("the review page's second try of a read that failed", () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final firstRead = Completer<void>();
        var reads = 0;
        final intents = StreamController<List<UploadIntentRecord>>();
        final c = _reviewScope(
          _Review(
            gate,
            onItem: (uuid) {
              if (++reads > 1) {
                return gate.awaitVerified().then((_) => _reviewItem(uuid, 0));
              }
              firstRead.complete();
              return Future.error(StateError('the first read fails'));
            },
          ),
          intents: intents.stream,
        );
        final review = c.read(uploadReviewControllerFactoryProvider)();
        await review.start('b-1');
        intents.add([intentRecord('a', state: 'committing')]);
        await firstRead.future;
        await _afterQueuedWork(); // the item is now owed a read
        // The next list brings no change of state: the owed read is tried.
        intents.add([intentRecord('a', state: 'committing')]);
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        review.dispose();
        c.dispose();
        await intents.close();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test('a review action sent while the gate closes', () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final c = _reviewScope(
          _Review(gate, onConfirm: () => gate.awaitVerified().then((_) {})),
        );
        final review = c.read(uploadReviewControllerFactoryProvider)();
        await review.start('b-1');
        final shown = review.current!;
        unawaited(
          review.confirm(
            itemUuid: shown.itemUuid,
            reviewVersion: shown.reviewVersion,
            writeTags: false,
          ),
        );
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        expect(review.notice, isNotNull);
        review.dispose();
        c.dispose();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test("the Uploads page's Retry", () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final visibility = NotifierUploadsVisibility();
        final c = testContainer(
          db: db,
          overrides: [
            uploadManagerProvider.overrideWithValue(_RetryManager(gate)),
            uploadsVisibilityProvider.overrideWithValue(visibility),
            uploadUsageProvider.overrideWith(_NoUsage.new),
            uploadsOverviewProvider.overrideWith(
              (ref) => fakeUploadsOverview(const []),
            ),
            findUploadProvider.overrideWithValue(
              (itemUuid) async => intentRecord(
                itemUuid,
                state: 'failed',
                lastErrorRetryable: true,
              ),
            ),
          ],
        );
        final page = c.listen(uploadsStateProvider, (_, _) {});
        final notice = c.listen(uploadsNoticeProvider, (_, _) {});
        c.read(uploadsCommandsProvider).pressRowAction('i', .retry);
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        expect(notice.read(), isNotNull);
        page.close();
        notice.close();
        c.dispose();
        visibility.dispose();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test('the unfinished deletions read of the duplicates page', () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final jobs = await DeleteJobsHarness.create();
        await _verified(jobs.gate, jobs.instanceId);
        // The list is read without waiting; the job it names waits.
        jobs.api.onListJobs = (after, limit) async => DeletionJobPageDto(
          jobs: [_unfinishedJob('op-elsewhere')],
          nextAfter: null,
        );
        jobs.api.onGetJob = (op) => gate.awaitVerified().then(
          (_) => throw StateError('the gate never verifies'),
        );
        final h = DupHarness();
        h.pages['open']![null] = dupPage([dupPair('a1', 'b1')]);
        await h.open(
          extra: [deleteJobsManagerProvider.overrideWithValue(jobs.manager)],
        );
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        h.dispose();
        await jobs.dispose();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test("the deletion review's preview", () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final jobs = await DeleteJobsHarness.create();
        await _verified(jobs.gate, jobs.instanceId);
        jobs.api.onPreview = (targets) => gate.awaitVerified().then(
          (_) => throw StateError('the gate never verifies'),
        );
        final c = ProviderContainer(
          overrides: [
            deleteJobsManagerProvider.overrideWithValue(jobs.manager),
            trackSyncProvider.overrideWith(RunOnceTrackSync.new),
          ],
        );
        c.listen(trackSyncProvider, (_, _) {});
        await c.read(trackSyncProvider.future);
        final selection = c.read(trackSelectionControllerFactoryProvider)();
        final review = c.read(deletionReviewControllerFactoryProvider)(
          selection,
        );
        selection.select('a', baseRevision: 1);
        unawaited(review.requestPreview());
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        expect(review.stage, ReviewStage.failed);
        review.dispose();
        selection.dispose();
        c.dispose();
        await jobs.dispose();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test('a duplicates pair set aside, then undone', () async {
      final errors = await _unhandled(() async {
        final db = AppDatabase(memoryExecutor());
        final gate = _WatchedGate(db);
        final h = DupHarness();
        h.pages['open']![null] = dupPage([dupPair('a1', 'b1')]);
        h.api.onDismissPair = (a, b) async => dupStatus(a, b, 'dismissed');
        h.api.onRestorePair = (a, b) =>
            gate.awaitVerified().then((_) => dupStatus(a, b, 'open'));
        final dup = await h.open();
        final row = dup.pairs.first;
        expect(dup.setAside(row), isTrue);
        dup.undo(row);
        await gate.waiterPresent;
        gate.dispose();
        await _afterQueuedWork();
        expect(dup.message, isNotNull);
        h.dispose();
        await db.close();
      });
      expect(errors, isEmpty);
    });

    test('an upload transfer asking the server about its item', () async {
      final errors = await _unhandled(() async {
        final h = await UploadHarness.create();
        final asked = Completer<void>();
        h.api.onGetItem = (item) {
          if (!asked.isCompleted) asked.complete();
          // The connection is checked again: the status read waits for it.
          unawaited(h.gate.gate.startConnection('http://test'));
          return h.gate.gate.awaitVerified().then(
            (_) => UploadItem.fromJson(itemJson(item)),
          );
        };
        await _verified(h.gate, h.instanceId);
        await h.manager.addFiles([await h.file('a.flac', 'abc')]);
        await asked.future;
        h.gate.dispose();
        await _afterQueuedWork();
        await h.dispose();
      });
      expect(errors, isEmpty);
    });
  });

  test('a gate that is stopped keeps its waiters waiting; disposed, it '
      'errors them', () async {
    final errors = await _unhandled(() async {
      final db = AppDatabase(memoryExecutor());
      final gate = _WatchedGate(db);
      final outcomes = <String>[];
      unawaited(
        gate.awaitVerified().then(
          (_) => outcomes.add('verified'),
          onError: (Object e) => outcomes.add('${e.runtimeType}'),
        ),
      );
      await gate.waiterPresent;
      gate.stop();
      await _afterQueuedWork();
      expect(outcomes, isEmpty);
      gate.dispose();
      await _afterQueuedWork();
      expect(outcomes, ['BindingGateClosedException']);
      await db.close();
    });
    expect(errors, isEmpty);
  });
}
