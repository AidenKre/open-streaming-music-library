// A real UploadManager over its own in-memory database, for transfer cases
// that settle every content PUT and fire every timer by hand. Its intents are
// stored already allocated (fixed digests and lengths, no file on disk), the
// gate stands verified, and the case listens for each PUT the fake server
// receives and each timer the manager schedules, as they happen.
import 'dart:async';

import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';
import '../../helpers/upload_manager_harness.dart'
    show ManualTimer, ManualTimers;

/// The fake server, publishing each content PUT to the listeners as soon as
/// it has recorded it.
class PublishingUploadsApi extends FakeUploadsApi {
  PublishingUploadsApi({super.gate});

  final _received = StreamController<FakePut>.broadcast(sync: true);

  /// Each PUT, once it is in [puts].
  Stream<FakePut> get received => _received.stream;

  @override
  Future<UploadItem> putContent(
    String itemUuid,
    UploadSource source, {
    required int expectedLength,
    required String expectedSha256,
    void Function(int sentBytes)? onProgress,
    Future<void>? abortTrigger,
  }) {
    final answer = super.putContent(
      itemUuid,
      source,
      expectedLength: expectedLength,
      expectedSha256: expectedSha256,
      onProgress: onProgress,
      abortTrigger: abortTrigger,
    );
    _received.add(puts.last);
    return answer;
  }
}

/// A file source whose content is held in memory.
class _MemorySource extends FileUploadSource {
  _MemorySource({
    required super.path,
    required super.displayName,
    required super.length,
  });

  @override
  Stream<List<int>> openRead() => Stream.value(List.filled(length, 0x61));
}

class ControlledTransfer {
  ControlledTransfer._(this.db, this.token, this._lengths);

  /// A manager with [slots] transfer slots over the intents [allocated]
  /// (each `newIntent(id, index: i)`, stored `allocated`); not started.
  static Future<ControlledTransfer> create({
    required int slots,
    required List<String> allocated,
  }) async {
    final db = testDatabase(closeAtEnd: false);
    final token = await seedTestBinding(db, reconciled: true);
    final intents = [
      for (final (i, id) in allocated.indexed) newIntent(id, index: i),
    ];
    final t = ControlledTransfer._(db, token, {
      for (final i in intents) i.descriptor.path: i.descriptor.length,
    });
    final binding = ServerBindingRepository(db);
    final gate = FixedGate(
      BindingVerified(token: token, instanceId: testInstanceId),
      allowsToken: true,
    );
    final store = UploadIntentStore(db: db, binding: binding, clock: t.clock);
    await store.insertAll(token, intents, state: UploadIntentState.allocated);
    t.api = PublishingUploadsApi();
    t.submissions = DurableSubmission(db: db, binding: binding, clock: t.clock);
    t.manager = UploadManager(
      api: t.api,
      submissions: t.submissions,
      intents: store,
      binding: binding,
      gate: gate,
      clock: t.clock,
      feature: () async => AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(receivesPerDevice: slots),
        ),
        fromCache: false,
      ),
      isOffline: () => false,
      runs: UploadRunStore(db: db, binding: binding, clock: t.clock),
      importWithoutReview: () => false,
      unfinishedDeletionJobs: () async => null,
      timer: t._timer,
      passBackoff: BackoffSchedule(jitter: 0),
      transferBackoff: BackoffSchedule(jitter: 0),
      openSource: t._open,
      capabilities: linuxDevice,
    );
    return t;
  }

  final AppDatabase db;
  final String token;
  final Map<String, int> _lengths;
  final clock = FakeClock(startUtcMs: 9000);
  final timers = ManualTimers();
  late final PublishingUploadsApi api;
  late final DurableSubmission submissions;
  late final UploadManager manager;
  final _scheduled = StreamController<ManualTimer>.broadcast(sync: true);
  final _listeners = <StreamSubscription<Object>>[];

  Timer _timer(Duration d, void Function() f) {
    final t = timers.call(d, f) as ManualTimer;
    _scheduled.add(t);
    return t;
  }

  Future<FileUploadSource> _open(String path, {String? displayName}) async =>
      _MemorySource(
        path: path,
        displayName: displayName ?? path.split('/').last,
        length: _lengths[path]!,
      );

  /// Calls [onPut] with each content PUT the server receives from now on.
  void listenPuts(void Function(FakePut put) onPut) =>
      _listeners.add(api.received.listen(onPut));

  /// Calls [onTimer] with each timer the manager schedules from now on.
  void listenTimers(void Function(ManualTimer timer) onTimer) =>
      _listeners.add(_scheduled.stream.listen(onTimer));

  Future<void> dispose() async {
    await manager.quiesce();
    await submissions.quiesce();
    for (final l in _listeners) {
      await l.cancel();
    }
    await db.close();
  }
}
