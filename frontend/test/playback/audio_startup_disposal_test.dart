import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/playback_wiring.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_playback_engine.dart' show FakePlaybackEngine;
import '../helpers/test_database.dart';

class _HeldVolumePlayer extends FakePlaybackEngine {
  final volumeStarted = Completer<void>();
  final releaseVolume = Completer<void>();

  @override
  Future<void> setVolume(double volume) async {
    volumeStarted.complete();
    await releaseVolume.future;
  }
}

void main() {
  testWidgets(
    'disposing early OS playback wiring during volume restore is safe',
    (tester) async {
      SharedPreferences.setMockInitialValues({'audioVolume': 0.4});
      final prefs = await SharedPreferences.getInstance();
      final db = testDatabase();
      final player = _HeldVolumePlayer();
      final bridge = AudioServiceBridge();
      final c = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
          sharedPreferencesProvider.overrideWith((ref) async => prefs),
          streamQualityProvider.overrideWithValue('original'),
          playbackEngineProvider.overrideWithValue(player),
          audioServiceProvider.overrideWithValue(bridge),
        ],
      );
      final errors = <Object>[];
      // Binding happens before session activation. An early OS command
      // constructs the player, whose startup work can still be pending when
      // the provider scope is replaced.
      runZonedGuarded(() {
        c.listen(playbackWiringProvider, (_, _) {});
        unawaited(bridge.play());
      }, (error, _) => errors.add(error));
      await tester.pump();
      expect(player.volumeStarted.isCompleted, isTrue);
      expect(c.read(queuePlayerProvider).queue.sessionId, isNull);
      c.dispose();
      player.releaseVolume.complete();
      await tester.pump();
      await bridge.play(); // reaches no disposed player
      expect(
        errors,
        isEmpty,
        reason: 'startup must not publish after disposal',
      );
    },
  );
}
