// The PlaybackEngine API is free of just_audio types. Only the
// adapter (JustAudioEngine) talks to the plugin; the playback core and
// everything else in lib/ depend on the engine interface.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/lib_sources.dart';

const _adapter = 'lib/playback/just_audio_engine.dart';
const _interface = 'lib/playback/playback_engine.dart';
const _sessionAdapter = 'lib/playback/audio_session_port.dart';

/// Files in lib/ that import or export [package] (either quote style).
List<String> _referencing(String package, {required String except}) {
  final pattern = RegExp(
    '^\\s*(import|export)\\s+[\'"]package:$package/',
    multiLine: true,
  );
  return [
    for (final MapEntry(key: key, value: source) in libSources().entries)
      if (!key.endsWith('.g.dart') &&
          'lib/$key' != except &&
          pattern.hasMatch(source))
        'lib/$key',
  ];
}

/// The raw text of one lib file, given as `lib/...`; a file that is not
/// there fails the test.
String _source(String path) {
  final key = path.substring('lib/'.length);
  expect(libSources(), contains(key), reason: 'expected $path to exist');
  return libSources()[key]!;
}

void main() {
  test('only the JustAudioEngine adapter imports just_audio', () {
    _source(_adapter);
    expect(_referencing('just_audio', except: _adapter), isEmpty);
  });

  test('only the session port adapter imports audio_session', () {
    _source(_sessionAdapter);
    expect(_referencing('audio_session', except: _sessionAdapter), isEmpty);
  });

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

  test('only PlaybackRequests emits clicks and drives admission', () {
    const owner = 'lib/playback/playback_requests.dart';
    final allowed = {
      'clickRecorderProvider': {
        owner,
        'lib/services/history/click_recorder.dart',
      },
      'ClickRecorder(': {'lib/services/history/click_recorder.dart'},
      'admitReplacement(': {owner, 'lib/playback/queue_player.dart'},
      'activatePreparedSession(': {owner, 'lib/playback/queue_player.dart'},
    };
    final offenders = [
      for (final MapEntry(key: key, value: source) in libSources().entries)
        if (!key.endsWith('.g.dart'))
          for (final MapEntry(key: pattern, value: owners) in allowed.entries)
            if (!owners.contains('lib/$key') && source.contains(pattern))
              'lib/$key: $pattern',
    ];
    expect(offenders, isEmpty);
  });
}
