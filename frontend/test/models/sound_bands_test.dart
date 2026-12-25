import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/sound_bands.dart';

/// A tone of the shared file, and the mean power of the sines in each band.
class _Tone {
  _Tone(Map<String, dynamic> json)
    : name = json['name'] as String,
      sampleRate = json['sampleRate'] as int,
      windowFrames = json['windowFrames'] as int,
      levels = [for (final level in json['levels'] as List) level as num],
      _channels = [
        for (final channel in json['channels'] as List)
          [
            for (final sine in channel as List)
              (
                hz: (sine as Map)['hz'] as num,
                amplitude: sine['amplitude'] as num,
              ),
          ],
      ];

  final String name;
  final int sampleRate;
  final int windowFrames;
  final List<num> levels;
  final List<List<({num hz, num amplitude})>> _channels;

  double powerIn(int band) {
    var power = 0.0;
    for (final (:hz, :amplitude) in _channels.expand((sines) => sines)) {
      if (hz >= SoundBands.edgesHz[band] && hz < SoundBands.edgesHz[band + 1]) {
        power += amplitude * amplitude;
      }
    }
    return power / _channels.length;
  }
}

void _levelOfPower() {
  for (final (power, level) in const [
    (1.0, 1.0),
    (0.1, 5 / 6),
    (0.001, 0.5),
    (0.000001, 0.0),
    (0.0000001, 0.0),
    (0.0, 0.0),
    (4.0, 1.0),
  ]) {
    test('the power $power has the level ${level.toStringAsFixed(2)}', () {
      expect(SoundBands.levelOf(power), closeTo(level, 1e-9));
    });
  }
}

void _windowFrames() {
  test('a window is the power of two nearest to a tenth of a second', () {
    expect(
      [22050, 44100, 48000, 88200, 96000, 192000].map(SoundBands.windowFrames),
      [2048, 4096, 4096, 8192, 8192, 16384],
    );
  });
}

void _sharedTones() {
  test('the shared tones give the levels of the bands their sines are in', () {
    final file = File('test/fixtures/sound_levels/tones.json');
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    expect(json['edgesHz'], SoundBands.edgesHz);
    final allowed = json['allowedDifference'] as num;
    for (final entry in json['tones'] as List) {
      final tone = _Tone(entry as Map<String, dynamic>);
      expect(tone.levels, hasLength(SoundBands.count), reason: tone.name);
      expect(
        tone.windowFrames,
        SoundBands.windowFrames(tone.sampleRate),
        reason: tone.name,
      );
      for (var band = 0; band < SoundBands.count; band++) {
        final power = tone.powerIn(band);
        final isBesideSine =
            (band > 0 && tone.powerIn(band - 1) > 0) ||
            (band < SoundBands.count - 1 && tone.powerIn(band + 1) > 0);
        // A window spreads a sine a little into the bands beside its own.
        if (power == 0 && isBesideSine) continue;
        expect(
          tone.levels[band],
          closeTo(SoundBands.levelOf(power), allowed),
          reason: '${tone.name}, band $band',
        );
      }
    }
  });
}

void main() {
  group('the level of a power', _levelOfPower);
  group('the window', _windowFrames);
  group('the shared tones', _sharedTones);
}
