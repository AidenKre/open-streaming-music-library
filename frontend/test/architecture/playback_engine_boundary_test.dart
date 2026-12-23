// The PlaybackEngine API is free of just_audio types, and the playback model
// has no request entry points. The layering rules keep the plugins to their
// adapters and the start of playback to PlaybackRequests.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

const _interface = 'lib/playback/playback_engine.dart';

/// The raw text of one lib file, given as `lib/...`; a file that is not
/// there fails the test.
String _source(String path) {
  final key = path.substring('lib/'.length);
  expect(libSources(), contains(key), reason: 'expected $path to exist');
  return libSources()[key]!;
}

void main() {
  test('the engine interface declares an abstract interface class', () {
    final source = _source(_interface);
    expect(source, contains('abstract interface class PlaybackEngine'));
    expect(source, isNot(contains('just_audio')));
    expect(source, isNot(contains('audio_session')));
  });

  // Playback starts only through PlaybackRequests.submit;
  // the playback model has no request entry points of its own.
  test('the playback model declares none of the old entry points', () {
    final source = _source('lib/playback/queue_player.dart');
    for (final legacy in [
      RegExp(r'Future<void> play\('),
      RegExp(r'\bplayFromQueue\('),
      RegExp(r'\bplayFromTrackList\('),
      RegExp(r'\bplayNext\('),
      RegExp(r'\baddToQueue\('),
    ]) {
      expect(legacy.hasMatch(source), isFalse, reason: legacy.pattern);
    }
  });
}
