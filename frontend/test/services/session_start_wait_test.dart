// How long the start of the app waits for the saved server, and what an
// unverified server leaves working.
import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_wiring.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/lastfm/lastfm_now_playing.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_clock.dart';
import '../helpers/held_timers.dart';
import '../helpers/recording_queue_player.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

late AppDatabase _db;
late ControlledGate _controlled;

void main() {
  setUp(() async {
    _db = testDatabase();
    _controlled = ControlledGate(_db);
    addTearDown(_controlled.dispose);
    await seedTestBinding(_db, baseUrl: 'http://s');
    SharedPreferences.setMockInitialValues({'serverUrl': 'http://s'});
  });

  _silentServerTests();
  _uncheckedServerTests();
}

http.Response _healthy() => http.Response('{"message":"Healthy"}', 200);

/// A signed-in scope whose requests all go to [server].
List<Override> _session(Future<http.Response> Function(http.Request) server) {
  final transport = MockClient(server);
  return [
    ...sessionApiOverrides(
      authenticated: testApiClient('http://s', transport),
      unauthenticated: (url) => testApiClient(url, transport),
    ),
    ...sessionOverrides(
      db: _db,
      gate: _controlled.gate,
      credentials: testCredentials,
    ),
    credentialStoreTestOverride(),
  ];
}

void _silentServerTests() {
  group('a saved server that does not answer', () {
    final timers = HeldTimers(
      FakeClock(),
      shortest: const Duration(seconds: 2),
    );

    test(
      'the app opens offline after two seconds, and online once it answers',
      timers.during(() async {
        final asked = Completer<void>();
        var answers = false;
        final c = testContainer(
          overrides: _session((_) async {
            if (answers) return _healthy();
            if (!asked.isCompleted) asked.complete();
            return Completer<http.Response>().future;
          }),
        );
        SessionStart? started;
        unawaited(
          c
              .read(sessionServiceProvider)
              .resumeSavedSession()
              .then((start) => started = start),
        );
        await asked.future;

        await timers.elapse(const Duration(milliseconds: 1999));
        expect(started, isNull);
        await timers.elapse(const Duration(milliseconds: 1));
        expect(started?.kind, SessionStartKind.offline);
        expect(c.read(offlineModeProvider), isTrue);
        expect(c.read(sessionReadinessProvider).isReady, isTrue);

        answers = true;
        final online = Completer<void>();
        c.listen(offlineModeProvider, (_, offline) {
          if (!offline) online.complete();
        });
        await timers.elapse(const Duration(seconds: 5));
        await online.future;
      }),
    );
  });
}

void _uncheckedServerTests() {
  group('a server that answers but cannot be checked', () {
    test('a song that is played is counted', () async {
      final observations = StreamController<PlaybackObservation>.broadcast();
      addTearDown(observations.close);
      final clock = FakeClock();
      final c = testContainer(
        clock: clock,
        overrides: [
          ..._session((_) async => _healthy()),
          audioServiceProvider.overrideWithValue(AudioServiceBridge()),
          coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
          queuePlayerProvider.overrideWith(RecordingQueuePlayer.new),
          lastfmPlaybackSignalProvider.overrideWithValue((
            status: PlayerStatus.idle,
            itemId: null,
            trackUuid: null,
            atStart: false,
          )),
          listenObservationsProvider.overrideWithValue(observations.stream),
        ],
      )..listen(playbackWiringProvider, (_, _) {});

      await c.read(sessionServiceProvider).resumeSavedSession();
      await pumpEventQueue();
      _controlled.fail(ApiException(500, 'app/info broke'));
      await pumpEventQueue();
      expect(c.exists(listenRecorderProvider), isTrue);
      final recorder = c.read(listenRecorderProvider);
      await recorder.start();

      var sequence = 0;
      Future<void> at(int second, int item, [PlaybackTransitionCause? cause]) {
        observations.add(
          PlaybackObservation(
            runtimeId: 1,
            sequence: ++sequence,
            playlistRevision: 1,
            source: EngineSourceIdentity(
              sourceId: item,
              sessionId: 1,
              itemId: item,
              trackUuid: 't$item',
            ),
            position: Duration(seconds: second),
            duration: const Duration(seconds: 200),
            playing: true,
            processingState: EngineProcessingState.ready,
            transitionCause: cause,
            rate: 1.0,
            uncertain: false,
          ),
        );
        return pumpEventQueue();
      }

      for (var second = 0; second <= 4; second += 2) {
        await at(second, 1);
        clock.advance(const Duration(seconds: 2));
      }
      await at(0, 2, PlaybackTransitionCause.naturalAdvance);
      await recorder.idle;

      final plays = await (_db.select(
        _db.historyEvents,
      )..where((e) => e.kind.equals('play'))).get();
      expect([for (final play in plays) play.entityRef], ['t1']);
    });
  });
}
