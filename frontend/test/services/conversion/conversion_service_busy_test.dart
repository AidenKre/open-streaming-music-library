// A POST /jobs that meets the server's database_busy answer is sent again
// after the wait the server gave, at most twice (a repeat is harmless: the
// job_active guard), then the existing sentence shows.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/conversion/conversion_service.dart';

const _busyMessage = 'The server is busy. Try again in a moment.';

ApiException _busy({int retryAfterS = 1}) => ApiException(
  503,
  jsonEncode({
    'detail': {
      'error': databaseBusyCode,
      'message': _busyMessage,
      'retryable': true,
      'retry_after_s': retryAfterS,
    },
  }),
);

class _Jobs extends ConversionJobsNotifier {
  _Jobs(this.answers);

  /// One entry per send: an error to throw, or null to succeed.
  final List<Object?> answers;
  int sends = 0;
  int refreshes = 0;

  @override
  List<ConversionJob> build() => const [];

  @override
  Future<void> refreshAll() async => refreshes++;

  @override
  Future<ConversionJob> enqueue({
    required String uuidId,
    required String targetCodec,
    required int? targetBitrateKbps,
    required int? baseRevision,
  }) async {
    final answer = answers[sends++];
    if (answer != null) Error.throwWithStackTrace(answer, StackTrace.current);
    return ConversionJob(
      jobId: 1,
      uuidId: uuidId,
      targetCodec: targetCodec,
      targetContainer: 'm4a',
      status: const ConversionQueued(),
    );
  }
}

const _draft = ConversionDraft(
  uuidId: 'u1',
  sourceCodec: 'flac',
  sourceBitrateKbps: 900,
  revision: 1,
  allowedTargets: [ConversionTargetInfo(codec: 'aac', isLossless: false)],
  bitratePresets: [192],
);
const _choice = ConvertTargetChoice(codec: 'aac', bitrateKbps: 192);

void main() {
  ({ConversionService service, _Jobs jobs, List<Duration> waits}) scope(
    List<Object?> answers, {
    void Function(void Function(TrackUI?) setPlaying)? onWait,
  }) {
    final jobs = _Jobs(answers);
    final waits = <Duration>[];
    TrackUI? playing;
    late final ProviderContainer c;
    void setPlaying(TrackUI? track) {
      playing = track;
      c.invalidate(currentTrackProvider);
    }

    final service = Provider<ConversionService>(
      (ref) => ConversionService(
        ref,
        delay: (d) async {
          waits.add(d);
          onWait?.call(setPlaying);
        },
      ),
    );
    c = ProviderContainer(
      overrides: [
        currentTrackProvider.overrideWith((ref) => playing),
        conversionJobsProvider.overrideWith(() => jobs),
      ],
    );
    addTearDown(c.dispose);
    return (service: c.read(service), jobs: jobs, waits: waits);
  }

  test('a busy answer is sent again after the server\'s wait', () async {
    final s = scope([_busy(), null]);
    final error = await s.service.submit(_draft, _choice);
    expect(error, isNull);
    expect(s.jobs.sends, 2);
    expect(s.waits, [const Duration(seconds: 1)]);
  });

  test(
    'a second busy answer is sent again once more, and a third is final',
    () async {
      final s = scope([_busy(), _busy(), _busy()]);
      final error = await s.service.submit(_draft, _choice);
      expect(error, _busyMessage);
      expect(s.jobs.sends, 3, reason: 'the first send and at most two repeats');
      expect(s.waits, hasLength(2));
    },
  );

  test('the second repeat can succeed', () async {
    final s = scope([_busy(), _busy(), null]);
    expect(await s.service.submit(_draft, _choice), isNull);
    expect(s.jobs.sends, 3);
  });

  test('an answer that is not database_busy is never sent again', () async {
    final s = scope([ApiException(503, 'plain text')]);
    final error = await s.service.submit(_draft, _choice);
    expect(error, _busyMessage);
    expect(s.jobs.sends, 1);
    expect(s.waits, isEmpty);
  });

  test('job_active after a repeat still shows the running job', () async {
    final s = scope([
      _busy(),
      ApiException(
        409,
        jsonEncode({
          'detail': {'error': 'job_active'},
        }),
      ),
    ]);
    final error = await s.service.submit(_draft, _choice);
    expect(error, 'A conversion for this track is already in progress.');
    expect(s.jobs.refreshes, 1);
  });

  test(
    'a wait above the client cap is not waited and the busy sentence shows',
    () async {
      final s = scope([_busy(retryAfterS: 30), null]);
      final error = await s.service.submit(_draft, _choice);
      expect(error, _busyMessage);
      expect(s.jobs.sends, 1);
      expect(s.waits, isEmpty);
    },
  );

  test(
    'a track loaded in the player during the wait is not converted',
    () async {
      final s = scope(
        [_busy(), null],
        onWait: (setPlaying) => setPlaying(
          const TrackUI(
            uuidId: 'u1',
            createdAt: 0,
            lastUpdated: 0,
            title: 'T',
            artist: 'A',
            album: 'B',
            codec: 'flac',
            duration: 200,
            bitrateKbps: 900,
            sampleRateHz: 44100,
            channels: 2,
            hasAlbumArt: false,
          ),
        ),
      );
      final error = await s.service.submit(_draft, _choice);
      expect(error, convertWhilePlayingMessage);
      expect(s.jobs.sends, 1);
      expect(s.waits, [const Duration(seconds: 1)]);
    },
  );
}
