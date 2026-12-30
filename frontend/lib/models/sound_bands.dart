import 'dart:math';

/// How the levels of a sound are made. Every source computes them this way;
/// `test/fixtures/sound_levels/tones.json` holds tones and the levels they give.
///
/// Each channel of a window of [windowFrames] frames is weighted by a Hann
/// window and Fourier transformed. The power of a band is the sum over the
/// bins from its lower edge up to but not including its upper edge, scaled so
/// that a full-scale sine has the power 1, and averaged over the channels.
/// [levelOf] makes the level of it. The place of the levels is the middle of
/// the window.
abstract final class SoundBands {
  static const count = 16;

  /// The lower edge of each band, from low to high, and the upper edge of the
  /// last: 40 Hz to 16 kHz in equal steps for the ear.
  static const edgesHz = [
    40,
    58,
    85,
    123,
    179,
    260,
    378,
    550,
    800,
    1163,
    1692,
    2460,
    3578,
    5203,
    7566,
    11002,
    16000,
  ];

  /// Compared with a full-scale sine. What is quieter counts as silence.
  static const quietestDecibels = -60;

  /// The power of two nearest to a tenth of a second at [sampleRate].
  static int windowFrames(int sampleRate) =>
      1 << (log(sampleRate / 10) / ln2).round();

  /// From 0 at [quietestDecibels] and below to 1 at the power 1 and above,
  /// even in decibels.
  static double levelOf(double power) {
    final decibels = 10 * log(power) / ln10;
    return (1 - decibels / quietestDecibels).clamp(0, 1).toDouble();
  }
}
