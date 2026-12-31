// The entry that the engine says it came from when it reports one that cannot
// play offline.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:mocktail/mocktail.dart';

import '../helpers/playlist_audio_plugin.dart';
import '../helpers/queue_fixtures.dart';

/// Takes each insert once [insert] has completed.
class _HeldInsertPlugin extends PlaylistAudioPlugin {
  Completer<void>? insert;

  @override
  Future<void> insertAudioSource(int index, ja.AudioSource source) async {
    await insert?.future;
  }

  @override
  Future<void> removeAudioSourceAt(int index) async {}
}

void main() {
  setUpAll(() => registerFallbackValue(Duration.zero));
  _advanceTests();
  _rescueTests();
}

/// An offline engine that plays item 20, downloaded, with item 10 behind it.
Future<(JustAudioEngine, _HeldInsertPlugin, List<(int, int?)>)> _offline({
  String? nextFile,
}) async {
  final plugin = _HeldInsertPlugin();
  final engine = JustAudioEngine(plugin, isOfflineFn: () => true);
  addTearDown(engine.dispose);
  final reports = <(int, int?)>[];
  final heard = engine.unavailableAdvanceStream.listen(
    (e) => reports.add((e.itemId, e.fromItemId)),
  );
  addTearDown(heard.cancel);
  await engine.setSeed([
    playbackEntry(20, filePath: '/a'),
    playbackEntry(30, filePath: nextFile),
  ], currentItemId: 20);
  await pumpEventQueue();
  return (engine, plugin, reports);
}

void _advanceTests() {
  group('a move onto an unavailable entry', () {
    for (final duringEdit in [false, true]) {
      test(
        'a move onto an entry without a file '
        '${duringEdit ? 'during an edit ' : ''}names the entry it left',
        () async {
          final (engine, plugin, reports) = await _offline();
          if (duringEdit) {
            plugin.insert = Completer<void>();
            await engine.addEntries([playbackEntry(40)]);
          }

          plugin.moveTo(1);
          plugin.insert?.complete();
          await pumpEventQueue();

          expect(reports, [(30, 20)]);
        },
      );
    }
  });
}

void _rescueTests() {
  group('a vanished current file', () {
    test('a file that has gone is reported as its own entry, also when a seek '
        'left it before the report', () async {
      final (engine, plugin, reports) = await _offline(nextFile: '/b');
      plugin.insert = Completer<void>();
      await engine.addEntries([playbackEntry(40)]);
      await engine.refreshLoadedSourcesForAvailabilityChanges([
        playbackEntry(20),
      ]);
      await engine.seekToItem(30);

      plugin.insert!.complete();
      await pumpEventQueue();

      expect(reports, [(20, 20)]);
    });
  });
}
