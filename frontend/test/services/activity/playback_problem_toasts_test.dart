import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/activity/playback_problem_toasts.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_playback_engine.dart';
import '../../helpers/fake_recents_pager.dart' show track;
import '../../helpers/test_database.dart';

/// The library: the tracks 'a' to 'd', and one without a title. Reading
/// 'broken' fails.
class _Library extends Fake implements BrowseRepository {
  static const _titles = {
    'a': 'Blue Train',
    'b': 'So What',
    'c': 'Naima',
    'd': 'Lush Life',
    'untitled': ' ',
  };

  @override
  Future<TrackUI?> getTrack(String uuidId) async {
    if (uuidId == 'broken') throw StateError('track read failed');
    final title = _titles[uuidId];
    return title == null ? null : track(uuidId, title: title);
  }
}

/// Takes two seconds to repair the catalog's row of one missing download.
class _SlowRepairs extends Fake implements DownloadReconciliationService {
  final repaired = <String>[];

  @override
  Future<bool> reconcileTrack(String trackUuid) async {
    await Future<void>.delayed(const Duration(seconds: 2));
    repaired.add(trackUuid);
    return true;
  }
}

/// The listener, on a bus the test publishes to. The time is the tester's.
class _Toasts {
  _Toasts(this._tester, {List<Override> overrides = const []})
    : _overrides = overrides {
    _listener = _container.listen(playbackProblemToastsProvider, (_, _) {});
  }

  final WidgetTester _tester;
  final List<Override> _overrides;
  late final ProviderSubscription<void> _listener;
  late final _container = ProviderContainer.test(
    overrides: [
      browseRepositoryProvider.overrideWithValue(_Library()),
      ..._overrides,
    ],
  );

  void publish(PlaybackIssue issue) =>
      _container.read(playbackIssueBusProvider).publish(issue);

  /// The real player reports [trackUuids] as found missing together.
  Future<void> foundMissing(List<String> trackUuids) =>
      _container.read(queuePlayerProvider.notifier).reportIssues([
        for (final uuid in trackUuids)
          LocalFileMissing(uuid, '/music/$uuid.flac'),
      ]);

  void missing(String trackUuid) =>
      publish(LocalFileMissing(trackUuid, '/music/$trackUuid.flac'));

  /// Lets [milliseconds] pass, and gives the toasts since the last call.
  Future<List<String>> after(int milliseconds) async {
    await _tester.pump(Duration(milliseconds: milliseconds));
    await _tester.pump();
    final queue = _container.read(effectsQueueProvider);
    final commands = _container.read(effectsCommandsProvider);
    return [
      for (final queued in queue)
        if (commands.acknowledge(queued.id))
          switch (queued.effect) {
            ToastEffect(toast: ToastMessage(:final message, action: null)) =>
              message,
            final other => fail('$other is no toast without an action'),
          },
    ];
  }

  void stop() => _listener.close();
}

void _failureTests() {
  testWidgets(
    'each kind of failed source is told once, in words that also hold for '
    'a track that broke off in the middle',
    (tester) async {
      final toasts = _Toasts(tester);
      for (final kind in SourceFailureKind.values) {
        toasts.publish(PlaybackSourceFailed('a', kind));
        expect(await toasts.after(2000), switch (kind) {
          SourceFailureKind.missingLocalFile ||
          SourceFailureKind.replacedOnServer => isEmpty,
          SourceFailureKind.damagedLocalFile => [
            'Playback of the downloaded file of Blue Train failed',
          ],
          SourceFailureKind.gone => [
            'Playback of Blue Train failed. It is no longer on the server.',
          ],
          SourceFailureKind.transient => [
            'Playback of Blue Train failed. It could not be loaded from the '
                'server.',
          ],
          SourceFailureKind.unknown => [
            'Playback of Blue Train failed. The reason is not known.',
          ],
        }, reason: kind.name);
      }
    },
  );

  testWidgets('a failure that is only suspected is not told, the certain one '
      'after it once', (tester) async {
    final toasts = _Toasts(tester);
    const suspected = PlaybackSourceFailed(null, SourceFailureKind.unknown);
    toasts.publish(suspected);
    expect(await toasts.after(5000), isEmpty);

    toasts
      ..publish(suspected)
      ..publish(const PlaybackSourceFailed('a', SourceFailureKind.gone));
    expect(await toasts.after(5000), [
      'Playback of Blue Train failed. It is no longer on the server.',
    ]);
  });

  testWidgets('a track without a known name is "a track"', (tester) async {
    final toasts = _Toasts(tester);
    for (final uuid in ['left the library', 'untitled', 'broken']) {
      toasts.publish(PlaybackSourceFailed(uuid, SourceFailureKind.unknown));
      expect(await toasts.after(0), [
        'Playback of a track failed. The reason is not known.',
      ], reason: uuid);
    }
    toasts.publish(
      const PlaybackSourceFailed(
        'untitled',
        SourceFailureKind.damagedLocalFile,
      ),
    );
    expect(await toasts.after(0), [
      'Playback of the downloaded file of a track failed',
    ]);
    toasts.missing('left the library');
    expect(await toasts.after(1000), ['A downloaded file is missing']);
  });

  testWidgets('a fault inside the player is not told', (tester) async {
    final toasts = _Toasts(tester);
    toasts
      ..publish(PlaybackTaskFailed('window hydration', StateError('fault')))
      ..publish(
        const PlaybackEngineCommandFailed(
          EngineCommandFailure(
            runtimeId: 1,
            seedRevision: 1,
            playlistRevision: 1,
            command: null,
            reason: EngineCommandFailureReason.failed,
            diverged: false,
          ),
        ),
      )
      ..publish(const PlaybackSourceFailed('b', SourceFailureKind.gone));
    expect(await toasts.after(2000), [
      'Playback of So What failed. It is no longer on the server.',
    ]);
  });
}

void _missingFileTests() {
  testWidgets('one missing file gives one toast, though two issues tell of '
      'it', (tester) async {
    final toasts = _Toasts(tester);
    toasts
      ..missing('a')
      ..publish(
        const PlaybackSourceFailed('a', SourceFailureKind.missingLocalFile),
      )
      ..missing('a');
    expect(await toasts.after(1000), [
      'The downloaded file of Blue Train is missing',
    ]);
    expect(await toasts.after(5000), isEmpty);
  });

  testWidgets('files missing within a second of the first are told by their '
      'number, a later one by itself', (tester) async {
    final toasts = _Toasts(tester);
    toasts.missing('a');
    expect(await toasts.after(600), isEmpty);
    toasts.missing('b');
    expect(await toasts.after(399), isEmpty);
    toasts.missing('c');
    expect(await toasts.after(1), ['3 downloaded files are missing']);

    toasts.missing('d');
    expect(await toasts.after(1000), [
      'The downloaded file of Lush Life is missing',
    ]);
  });
}

void _slowRepairTests() {
  testWidgets('files the player finds missing together are one toast with '
      'their whole number, however long the repair of each takes', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final repairs = _SlowRepairs();
    final toasts = _Toasts(
      tester,
      overrides: [
        databaseProvider.overrideWithValue(testDatabase()),
        coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
        streamQualityProvider.overrideWithValue('original'),
        playbackEngineProvider.overrideWithValue(FakePlaybackEngine()),
        downloadReconciliationServiceProvider.overrideWithValue(repairs),
      ],
    );
    final reported = toasts.foundMissing(['c', 'a', 'd', 'b']);
    expect(await toasts.after(1000), ['4 downloaded files are missing']);
    expect(await toasts.after(9000), isEmpty);
    await reported;
    expect(repairs.repaired, ['c', 'a', 'd', 'b']);
  });
}

void _stopTests() {
  testWidgets('nothing is told once nobody watches the listener', (
    tester,
  ) async {
    final toasts = _Toasts(tester);
    toasts.publish(const PlaybackSourceFailed('a', SourceFailureKind.gone));
    expect(await toasts.after(0), hasLength(1));
    toasts.missing('b');
    await tester.pump();
    toasts.stop();
    // An unwatched provider goes in a timer of its own, not at once.
    await tester.pump(const Duration(milliseconds: 1));
    toasts.publish(const PlaybackSourceFailed('a', SourceFailureKind.gone));
    expect(await toasts.after(2000), isEmpty);
  });
}

void main() {
  _failureTests();
  _missingFileTests();
  _slowRepairTests();
  _stopTests();
}
