import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_triggers.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/queue_warm_service.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_container.dart';

/// The tasks in the order they were told to stop.
final _stopped = <String>[];

class _Binding extends Fake implements ServerBindingRepository {
  @override
  Future<void> fence() async {}
}

class _Playback extends QueuePlayer {
  @override
  AudioState build() => const AudioState();
  @override
  Future<void> quiesce() async => _stopped.add('playback');
}

class _Preview extends PreviewPlayer {
  @override
  PreviewState build() => const PreviewState();
  @override
  Future<void> quiesce() async => _stopped.add('preview');
}

class _Warm extends Fake implements QueueWarmService {
  @override
  Future<void> quiesce() async => _stopped.add('queue-warm');
}

class _Listens extends Fake implements ListenRecorder {
  @override
  Future<void> quiesce() async => _stopped.add('listens');
}

class _Triggers extends Fake implements HistorySyncTriggers {
  @override
  void dispose() => _stopped.add('history triggers');
}

class _Runner extends Fake implements SingleFlightRunner {
  _Runner(this.name);
  @override
  final String name;
  @override
  Future<void> quiesce() async => _stopped.add(name);
}

class _StuckUploads extends Fake implements UploadManager {
  @override
  Future<void> quiesce() async {
    _stopped.add('uploads');
    throw StateError('stuck');
  }
}

class _Deletions extends Fake implements DeleteJobsManager {
  @override
  Future<void> quiesce() async => _stopped.add('delete-jobs');
}

class _Submissions extends Fake implements DurableSubmission {
  @override
  Future<void> quiesce() async => _stopped.add('submissions');
}

void main() {
  test('a task that cannot be stopped is reported by its own name, and the '
      'others are stopped in their order', () async {
    _stopped.clear();
    SharedPreferences.setMockInitialValues({});
    final c = testContainer(
      offline: true,
      overrides: [
        serverBindingRepositoryProvider.overrideWithValue(_Binding()),
        localResettablesProvider.overrideWithValue(const []),
        queuePlayerProvider.overrideWith(_Playback.new),
        previewPlayerProvider.overrideWith(_Preview.new),
        queueWarmServiceProvider.overrideWithValue(_Warm()),
        listenRecorderProvider.overrideWithValue(_Listens()),
        historySyncTriggersProvider.overrideWithValue(_Triggers()),
        historyRunnerProvider.overrideWithValue(_Runner('history')),
        uploadManagerProvider.overrideWithValue(_StuckUploads()),
        deleteJobsManagerProvider.overrideWithValue(_Deletions()),
        ownedFileCleanupRunnerProvider.overrideWithValue(
          _Runner('owned-file-cleanup'),
        ),
        durableSubmissionProvider.overrideWithValue(_Submissions()),
      ],
    );
    // A reset stops only what was built.
    for (final built in <ProviderListenable<Object?>>[
      previewPlayerProvider,
      queueWarmServiceProvider,
      listenRecorderProvider,
      historySyncTriggersProvider,
      historyRunnerProvider,
      uploadManagerProvider,
      deleteJobsManagerProvider,
      ownedFileCleanupRunnerProvider,
      durableSubmissionProvider,
    ]) {
      c.read(built);
    }

    final report = await c
        .read(localResetServiceProvider)
        .reset()
        .then<Object?>((_) => null, onError: (Object e) => e);

    final failure = (report! as LocalResetException).failures.single;
    expect(failure.step, 'uploads');
    expect(failure.kind, ResetFailureKind.stop);
    expect('$report', contains('uploads: Bad state: stuck'));
    expect(_stopped, [
      'playback',
      'queue-warm',
      'listens',
      'preview',
      'history triggers',
      'history',
      'uploads',
      'delete-jobs',
      'owned-file-cleanup',
      'submissions',
    ]);
  });
}
