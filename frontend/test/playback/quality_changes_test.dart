import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/running_queue.dart';

void main() => _twoChangesWhileThePlayerIsBusy();

void _twoChangesWhileThePlayerIsBusy() {
  group('two quality changes while the player is busy', () {
    test('end at the one chosen last', () async {
      final queue = await RunningQueue.create(
        ['a', 'b'],
        downloaded: ['a'],
        api: testApiClient(
          'http://s',
          MockClient((_) async => http.Response('{"quality": "128"}', 200)),
        ),
      );
      final seeding = Completer<void>();
      final held = Completer<void>();
      queue.engine.beforeSeed = (_) {
        queue.engine.beforeSeed = null;
        seeding.complete();
        return held.future;
      };
      final started = queue.start(['a', 'b'], at: 'a');
      await seeding.future;

      final settings = queue.container.read(settingsProvider.notifier);
      await settings.setStreamQualityFull('128');
      await queue.container.pump();
      settings.setStreamQualityTemporary('320');
      await queue.container.pump();
      held.complete();
      await started;

      // The download playing leaves the later, temporary change no rebuild.
      expect(queue.engine.rebuilds.single.$2, '320');
      expect(queue.engine.lastStreamQuality, '320');
    });
  });
}
