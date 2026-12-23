import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/activity/playback_problem_toasts.dart';

import '../../helpers/fake_recents_pager.dart' show track;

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

/// The listener, on a bus the test publishes to. The time is the tester's.
class _Toasts {
  _Toasts(this._tester) {
    _listener = _container.listen(playbackProblemToastsProvider, (_, _) {});
  }

  final WidgetTester _tester;
  late final ProviderSubscription<void> _listener;
  final _container = ProviderContainer.test(
    overrides: [browseRepositoryProvider.overrideWithValue(_Library())],
  );

  void publish(PlaybackIssue issue) =>
      _container.read(playbackIssueBusProvider).publish(issue);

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
  testWidgets('each kind of failed source is told once in its own words', (
    tester,
  ) async {
    final toasts = _Toasts(tester);
    for (final kind in SourceFailureKind.values) {
      toasts.publish(PlaybackSourceFailed('a', kind));
      expect(await toasts.after(2000), switch (kind) {
        SourceFailureKind.missingLocalFile => isEmpty,
        SourceFailureKind.damagedLocalFile => [
          'The downloaded file of Blue Train could not be played',
        ],
        SourceFailureKind.gone => [
          "Blue Train didn't play. It is no longer on the server.",
        ],
        SourceFailureKind.transient => [
          "Blue Train didn't play. It could not be loaded from the server.",
        ],
        SourceFailureKind.unknown => [
          "Blue Train didn't play. The reason is not known.",
        ],
      }, reason: kind.name);
    }
  });

  testWidgets('a track without a known name is "a track"', (tester) async {
    final toasts = _Toasts(tester);
    for (final uuid in [null, 'left the library', 'untitled', 'broken']) {
      toasts.publish(PlaybackSourceFailed(uuid, SourceFailureKind.unknown));
      expect(await toasts.after(0), [
        "A track didn't play. The reason is not known.",
      ], reason: '$uuid');
    }
    toasts.publish(
      const PlaybackSourceFailed(null, SourceFailureKind.damagedLocalFile),
    );
    expect(await toasts.after(0), [
      'The downloaded file of a track could not be played',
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
      "So What didn't play. It is no longer on the server.",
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
  _stopTests();
}
