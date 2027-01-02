import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/facts_text.dart';

void main() {
  test('the known facts are joined in order, without null and blank ones', () {
    expect(joinKnownFacts(['Ann', null, '', ' ', 'Air']), 'Ann · Air');
    expect(joinKnownFacts([null, 'Air']), 'Air');
  });

  test('no known fact is null', () {
    expect(joinKnownFacts([]), isNull);
    expect(joinKnownFacts([null, '', ' ']), isNull);
  });

  test('the audio of a file is told by its bit depth, or by its bitrate where '
      'it has none', () {
    expect(
      audioFormatText(
        'FLAC',
        bitDepth: 16,
        bitrateKbps: 900,
        sampleRateHz: 44100,
      ),
      'FLAC · 16 bit · 44.1 kHz',
    );
    expect(
      audioFormatText('MP3', bitrateKbps: 319.6, sampleRateHz: 48000),
      'MP3 · 320 kbps · 48 kHz',
    );
    expect(audioFormatText('MP3'), 'MP3');
    expect(audioFormatText(null), isNull);
  });
}
