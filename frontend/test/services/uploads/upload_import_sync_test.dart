// The library sync follows an item becoming imported or duplicate in the local
// intents, whoever wrote it (the status poll, a review answer, a review
// re-read) and whether or not a review page shows the item. Model code, no page
// involved. A sync that fails, or does not run (offline, no verified
// connection), is tried again on the shared background runner's backoff, a
// bounded number of times; it never changes the import's row.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show UploadIntentsCompanion;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/providers.dart'
    show serverBindingRepositoryProvider, trackSyncProvider;
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/uploads/upload_import_sync.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_manager.dart'
    show uploadIntentStoreProvider;

import '../../helpers/fake_clock.dart';
import '../../helpers/query_probes.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart' show newIntent, seedUploadRun;
import '../../helpers/upload_manager_harness.dart' show ManualTimers;

/// The grouped counts the sync is fed: the number of items in each state.
Map<UploadItemState, int> _counts(Map<String, String> states) {
  final counts = <UploadItemState, int>{};
  for (final state in states.values.map(UploadItemState.of)) {
    counts[state] = (counts[state] ?? 0) + 1;
  }
  return counts;
}

void main() {
  _neverSentTests();

  late int syncs;
  late Completer<void>? gate;
  late Exception? error;
  late bool ran;
  late ManualTimers timers;
  late UploadImportSync sync;

  setUp(() {
    syncs = 0;
    gate = null;
    error = null;
    ran = true;
    timers = ManualTimers();
    sync = UploadImportSync(
      () async {
        syncs++;
        await gate?.future;
        if (error != null) throw error!;
        return ran;
      },
      timer: timers.call,
      backoff: BackoffSchedule(jitter: 0),
    );
  });
  tearDown(() => sync.close());

  /// An item turning imported (a new item each time).
  var n = 0;
  void anImport() {
    final uuid = 'x-${n++}';
    sync.onStateCounts(_counts({uuid: 'committing'}));
    sync.onStateCounts(_counts({uuid: 'imported'}));
  }

  test('rows already ended when first seen ask for nothing', () async {
    sync.onStateCounts(_counts({'a': 'imported', 'b': 'duplicate'}));
    await pumpEventQueue();
    expect(syncs, 0);
  });

  test('an item turning imported asks for one library sync', () async {
    sync.onStateCounts(_counts({'a': 'committing', 'b': 'review_ready'}));
    sync.onStateCounts(_counts({'a': 'imported', 'b': 'review_ready'}));
    await pumpEventQueue();
    expect(syncs, 1);

    // The same state again is no new import.
    sync.onStateCounts(_counts({'a': 'imported', 'b': 'review_ready'}));
    await pumpEventQueue();
    expect(syncs, 1);
  });

  test('closed as a duplicate also asks for a sync', () async {
    sync.onStateCounts(_counts({'a': 'review_submitted'}));
    sync.onStateCounts(_counts({'a': 'duplicate'}));
    await pumpEventQueue();
    expect(syncs, 1);
  });

  test('other changes ask for nothing', () async {
    sync.onStateCounts(_counts({'a': 'committing', 'b': 'review_ready'}));
    sync.onStateCounts(_counts({'a': 'review_ready', 'b': 'cancelled'}));
    sync.onStateCounts(_counts({'a': 'duplicate_conflict', 'b': 'cancelled'}));
    await pumpEventQueue();
    expect(syncs, 0);
  });

  test('several imports in one change are one sync', () async {
    sync.onStateCounts(_counts({'a': 'committing', 'b': 'committing'}));
    sync.onStateCounts(_counts({'a': 'imported', 'b': 'duplicate'}));
    await pumpEventQueue();
    expect(syncs, 1);
  });

  test(
    'imports while a sync runs give exactly one more sync after it',
    () async {
      gate = Completer<void>();
      sync.onStateCounts(
        _counts({'a': 'committing', 'b': 'committing', 'c': 'committing'}),
      );
      sync.onStateCounts(
        _counts({'a': 'imported', 'b': 'committing', 'c': 'committing'}),
      );
      await pumpEventQueue();
      expect(syncs, 1);
      sync.onStateCounts(
        _counts({'a': 'imported', 'b': 'imported', 'c': 'committing'}),
      );
      sync.onStateCounts(
        _counts({'a': 'imported', 'b': 'imported', 'c': 'imported'}),
      );
      await pumpEventQueue();
      expect(syncs, 1);

      final first = gate!;
      gate = null;
      first.complete();
      await pumpEventQueue();
      expect(syncs, 2);
    },
  );

  test('a failed sync is not thrown and the next import still syncs, at '
      'the retry', () async {
    error = Exception('offline');
    sync.onStateCounts(_counts({'a': 'committing', 'b': 'committing'}));
    sync.onStateCounts(_counts({'a': 'imported', 'b': 'committing'}));
    await pumpEventQueue();
    expect(syncs, 1);

    error = null;
    sync.onStateCounts(_counts({'a': 'imported', 'b': 'imported'}));
    await pumpEventQueue();
    expect(syncs, 1, reason: 'the import waits for the pending retry');
    timers.fire();
    await pumpEventQueue();
    expect(syncs, 2);
  });

  group('a sync that did not happen is tried again', () {
    test('one that did not run (false) is tried again after the first '
        'backoff step, and not again once one ran', () async {
      ran = false;
      anImport();
      await pumpEventQueue();
      expect(syncs, 1);
      expect(
        [for (final t in timers.active) t.duration],
        [const Duration(seconds: 1)],
      );

      ran = true;
      timers.fire();
      await pumpEventQueue();
      expect(syncs, 2);
      expect(timers.active, isEmpty);
    });

    test('one that threw is tried again the same way', () async {
      error = Exception('server error');
      anImport();
      await pumpEventQueue();
      expect(syncs, 1);
      error = null;
      timers.fire();
      await pumpEventQueue();
      expect(syncs, 2);
      expect(timers.active, isEmpty);
    });

    test('the waits grow, and after five tries again it stops until the '
        'next import', () async {
      ran = false;
      anImport();
      await pumpEventQueue();
      final waits = <Duration>[];
      while (timers.active.isNotEmpty) {
        waits.add(timers.active.single.duration);
        timers.fire();
        await pumpEventQueue();
      }
      expect(syncs, 6);
      expect(waits, const [
        Duration(seconds: 1),
        Duration(seconds: 2),
        Duration(seconds: 4),
        Duration(seconds: 8),
        Duration(seconds: 16),
      ]);

      // A later import asks again, at once.
      anImport();
      await pumpEventQueue();
      expect(syncs, 7);
    });

    test('closing cancels a pending retry and ignores later imports', () async {
      ran = false;
      anImport();
      await pumpEventQueue();
      expect(timers.active, hasLength(1));
      await sync.close();
      expect(timers.active, isEmpty);
      anImport();
      await pumpEventQueue();
      expect(syncs, 1);
    });
  });

  // The sync must not hang on Riverpod listeners (Riverpod 3 pauses a provider
  // nobody listens to, and the manager is only listened while an Uploads page
  // is shown). Read once, never listened: an import still syncs.
  test('wired to the store: an import syncs while nothing listens', () async {
    final intents = StreamController<Map<UploadItemState, int>>.broadcast();
    var wired = 0;
    final container = ProviderContainer(
      overrides: [
        uploadIntentStoreProvider.overrideWithValue(_Store(intents.stream)),
        serverBindingRepositoryProvider.overrideWithValue(_Binding()),
        uploadLibrarySyncProvider.overrideWithValue(() async {
          wired++;
          return true;
        }),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await intents.close();
    });
    container.read(uploadImportSyncProvider);
    await pumpEventQueue();

    intents.add(_counts({'a': 'committing'}));
    await pumpEventQueue();
    intents.add(_counts({'a': 'imported'}));
    await pumpEventQueue();
    expect(wired, 1);
  });

  test('a sync that did not run leaves the upload rows alone', () async {
    final intents = StreamController<Map<UploadItemState, int>>.broadcast();
    final store = _Store(intents.stream);
    var wired = 0;
    final container = ProviderContainer(
      overrides: [
        uploadIntentStoreProvider.overrideWithValue(store),
        serverBindingRepositoryProvider.overrideWithValue(_Binding()),
        uploadLibrarySyncProvider.overrideWithValue(() async {
          wired++;
          return false;
        }),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await intents.close();
    });
    container.read(uploadImportSyncProvider);
    await pumpEventQueue();
    intents.add(_counts({'a': 'committing'}));
    await pumpEventQueue();
    intents.add(_counts({'a': 'imported'}));
    await pumpEventQueue();
    expect(wired, 1);
    expect(store.other, isEmpty, reason: 'only watched, never written');
  });

  test('disposing the scope stops it', () async {
    final intents = StreamController<Map<UploadItemState, int>>.broadcast();
    var wired = 0;
    final container = ProviderContainer(
      overrides: [
        uploadIntentStoreProvider.overrideWithValue(_Store(intents.stream)),
        serverBindingRepositoryProvider.overrideWithValue(_Binding()),
        uploadLibrarySyncProvider.overrideWithValue(() async {
          wired++;
          return true;
        }),
      ],
    );
    container.read(uploadImportSyncProvider);
    await pumpEventQueue();
    intents.add(_counts({'a': 'committing'}));
    await pumpEventQueue();
    container.dispose();
    await pumpEventQueue();
    expect(intents.hasListener, isFalse);
    await intents.close();
    expect(wired, 0);
  });

  test('with 300 intents an import is seen from the grouped counts alone: '
      'no intent row is read, and the sync is asked once', () async {
    final counter = RowCounter(where: (sql) => sql.contains('upload_intents'));
    final db = testDatabase(interceptor: counter);
    final token = await seedTestBinding(db, reconciled: true);
    await db.batch((b) {
      for (var n = 0; n < 300; n++) {
        b.insert(
          db.uploadIntents,
          UploadIntentsCompanion.insert(
            itemUuid: 'i-$n',
            batchUuid: 'b-${n % 30}',
            selectionIndex: n,
            displayName: 'f$n.flac',
            lastState: n % 2 == 0 ? 'imported' : 'committing',
            localBindingId: token,
            createdAt: 1,
            updatedAt: 1,
          ),
        );
      }
    });
    final store = _ForwardingStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: const SystemClock(),
    );
    var wired = 0;
    final synced = Completer<void>();
    final container = testContainer(
      db: db,
      overrides: [
        uploadIntentStoreProvider.overrideWithValue(store),
        uploadLibrarySyncProvider.overrideWithValue(() async {
          wired++;
          if (!synced.isCompleted) synced.complete();
          return true;
        }),
      ],
      disposeAtEnd: false,
    );
    counter
      ..rows = 0
      ..counting = true;
    final sync = container.read(uploadImportSyncProvider);
    // The scope first, then the import sync: their live reads end before
    // the database closes.
    addTearDown(() async {
      container.dispose();
      await sync.close();
    });
    await store.delivers({.imported: 150, .committing: 150});
    expect(wired, 0, reason: 'what was there when it started is no import');
    expect(sync.owed, isFalse);

    await db.customUpdate(
      "UPDATE upload_intents SET last_state = 'imported' "
      "WHERE item_uuid = 'i-1'",
      updates: {db.uploadIntents},
    );
    await store.delivers({.imported: 151, .committing: 149});
    await synced.future;
    counter.counting = false;
    expect(wired, 1);
    expect(counter.rows, lessThan(10), reason: 'two grouped answers');
  });

  // The plain sync returns at once while another sync runs (a resume, a
  // periodic sync), and that pull may predate the import. The import asks for a
  // fresh pull: it waits out the running one, then pulls.
  group('the import asks for a fresh pull', () {
    test('an import while another sync is in flight is one fresh pull, '
        'never the plain sync', () async {
      final listened = Completer<void>();
      final intents = StreamController<Map<UploadItemState, int>>.broadcast(
        sync: true,
        onListen: listened.complete,
      );
      final entered = Completer<void>();
      final track = RecordingTrackSync(
        onFresh: () {
          entered.complete();
          return true;
        },
      );
      final container = testContainer(
        overrides: [
          uploadIntentStoreProvider.overrideWithValue(_Store(intents.stream)),
          serverBindingRepositoryProvider.overrideWithValue(_Binding()),
          trackSyncProvider.overrideWith(() => track),
        ],
        disposeAtEnd: false,
      );
      addTearDown(() async {
        container.dispose();
        await intents.close();
      });
      container.read(uploadImportSyncProvider);
      await listened.future;

      intents.add(_counts({'a': 'committing'}));
      intents.add(_counts({'a': 'imported'}));
      await entered.future;
      expect(
        track.syncs,
        0,
        reason: 'the plain sync is a no-op while another one runs',
      );
      expect(track.freshSyncs, 1);

      intents.add(_counts({'a': 'imported'}));
      expect(track.syncs, 0);
      expect(track.freshSyncs, 1);
    });
  });
}

/// Picked files that the library already has are never sent: no import.
void _neverSentTests() {
  test('files the library had when they were picked start no sync, and the '
      'first import after them starts its own at once', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db, reconciled: true);
    final clock = FakeClock();
    final store = _ForwardingStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: clock,
    );
    await seedUploadRun(
      db,
      runId: 'r-1',
      bindingToken: token,
      state: 'sending',
    );
    var syncs = 0;
    final synced = Completer<void>();
    final container = testContainer(
      db: db,
      clock: clock,
      overrides: [
        uploadIntentStoreProvider.overrideWithValue(store),
        uploadLibrarySyncProvider.overrideWithValue(() async {
          syncs++;
          if (!synced.isCompleted) synced.complete();
          return true;
        }),
      ],
      disposeAtEnd: false,
    );
    final sync = container.read(uploadImportSyncProvider);
    addTearDown(() async {
      container.dispose();
      await sync.close();
    });
    await store.delivers({});

    await store.insertAll(token, [
      for (final i in [0, 1, 2]) newIntent('known-$i', index: i, runId: 'r-1'),
    ], state: .duplicate);
    await store.insertAll(token, [
      newIntent('new', batch: 'b-2', runId: 'r-1'),
    ], state: .allocated);
    await store.deliversWhere(
      (counts) => counts[UploadItemState.allocated] == 1,
    );
    expect((syncs, sync.owed), (0, false));

    // No time has passed on the clock, so a sync before this one would hold it
    // back for a minute.
    await store.update(token, ['new'], lastState: const Value('imported'));
    await store.deliversWhere(
      (counts) => counts[UploadItemState.imported] == 1,
    );
    await synced.future;
    expect(syncs, 1);
  });

  test('a file that was sent and one of a ZIP count as duplicates that '
      'arrived, a picked file that was never sent does not', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db, reconciled: true);
    final store = _ForwardingStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: FakeClock(),
    );
    await seedUploadRun(db, runId: 'r-1', bindingToken: token, state: 'done');
    await store.insertAll(token, [
      for (final i in [0, 1, 2]) newIntent('known-$i', index: i, runId: 'r-1'),
      newIntent('sent', index: 3, runId: 'r-1'),
      newIntent('of-a-zip', batch: 'b-2'),
    ], state: .duplicate);
    await store.update(token, [
      'sent',
    ], transferOperationUuid: const Value('op'));

    expect(await store.watchStateCounts(token).first, {
      UploadItemState.duplicate: 2,
    });
  });
}

/// The real store, recording each grouped count map as it is delivered to
/// the import sync.
class _ForwardingStore extends UploadIntentStore {
  _ForwardingStore({
    required super.db,
    required super.binding,
    required super.clock,
  });

  final delivered = <Map<UploadItemState, int>>[];
  final _waiters =
      <(bool Function(Map<UploadItemState, int>), Completer<void>)>[];

  /// Completes once [counts] has been delivered (at once if it was).
  Future<void> delivers(Map<UploadItemState, int> counts) =>
      deliversWhere((delivered) => mapEquals(delivered, counts));

  /// Completes once counts that [matches] were delivered (at once if they
  /// were).
  Future<void> deliversWhere(
    bool Function(Map<UploadItemState, int> counts) matches,
  ) {
    if (delivered.any(matches)) return Future.value();
    final waiter = Completer<void>();
    _waiters.add((matches, waiter));
    return waiter.future;
  }

  @override
  Stream<Map<UploadItemState, int>> watchStateCounts(String bindingToken) =>
      super.watchStateCounts(bindingToken).map((counts) {
        delivered.add(counts);
        for (final w in [..._waiters]) {
          if (w.$1(counts)) {
            _waiters.remove(w);
            w.$2.complete();
          }
        }
        return counts;
      });
}

class _Store implements UploadIntentStore {
  _Store(this.stream);
  final Stream<Map<UploadItemState, int>> stream;

  /// Every call other than [watchStateCounts].
  final other = <Symbol>[];
  @override
  Stream<Map<UploadItemState, int>> watchStateCounts(String bindingToken) {
    expect(bindingToken, 'bind');
    return stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    other.add(invocation.memberName);
    return super.noSuchMethod(invocation);
  }
}

class _Binding implements ServerBindingRepository {
  @override
  Future<ServerBindingRecord?> current() async => const ServerBindingRecord(
    instanceId: 'inst-1',
    localBindingId: 'bind',
    lastBaseUrl: 'http://srv:1',
    boundAtMs: 0,
    catalogReconciled: true,
    userId: 1,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
