import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/server_binding_gate.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/listen_fixtures.dart';
import '../../helpers/logged_failures.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

void main() {
  _syncFailure();
  _listenFailure();
}

void _syncFailure() {
  group('a history sync that fails for an unexpected reason', () {
    test('leaves its cause and stack in the log', () async {
      final db = testDatabase();
      await seedTestBinding(db);
      final log = LoggedFailures();
      final c = testContainer(
        db: db,
        overrides: [
          log.override,
          autoVerifiedGateOverride(),
          appInfoProvider.overrideWith(
            (ref) async => const AppInfo(
              features: FeatureBlocks(history: HistoryFeature(version: 1)),
            ),
          ),
          historyRepositoryProvider.overrideWith((ref) => _BrokenBatches(db)),
        ],
      );
      await c.read(serverBindingGateProvider).awaitVerified();
      await c.read(historySyncServiceProvider).runPass({'poll'});
      expect('${log.errors.single}', contains('disk I/O error'));
      expect(log.stacks.single, isNotNull);
    });
  });
}

void _listenFailure() {
  group('a listen that cannot be saved', () {
    test('is logged with its stack, and its notice goes with the next '
        'listen saved', () async {
      final db = testDatabase();
      await seedTestBinding(db);
      final observations = StreamController<PlaybackObservation>.broadcast();
      addTearDown(observations.close);
      final clock = FakeClock();
      final log = LoggedFailures();
      final c = testContainer(
        db: db,
        clock: clock,
        overrides: [
          log.override,
          listenObservationsProvider.overrideWithValue(observations.stream),
          historyRepositoryProvider.overrideWith(
            (ref) => FlakyHistory(db)..failFinalizations = 1,
          ),
        ],
      );
      final recorder = c.read(listenRecorderProvider);
      await recorder.start();
      var sequence = 0;
      Future<void> heard(int item, int seconds) async {
        clock.advance(Duration(seconds: seconds));
        observations.add(playingObservation(++sequence, item, seconds));
        await pumpEventQueue();
        await recorder.idle;
      }

      await heard(1, 0);
      await heard(1, 4);
      await heard(2, 0); // the first listen ends and cannot be saved
      final notice = c.read(listenRecordingErrorProvider);
      expect(notice.value, contains('disk full'));
      expect('${log.errors.single}', contains('disk full'));
      expect(log.stacks.single, isNotNull);
      await heard(2, 4);
      await heard(3, 0); // the second one is saved
      expect(notice.value, isNull);
    });
  });
}

class _BrokenBatches extends HistoryRepository {
  _BrokenBatches(super.db);
  @override
  Future<HistoryUploadBatch?> nextUploadBatch(
    String bindingToken, {
    int maxEvents = HistoryRepository.maxBatchEvents,
    int maxBytes = HistoryRepository.maxBatchBytes,
  }) async => throw StateError('disk I/O error');
}
