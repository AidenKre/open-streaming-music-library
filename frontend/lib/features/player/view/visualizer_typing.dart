import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/view/visualizer_line.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/noise.dart';

// The measures here are from the approved drawing: see tokens.dart.

const _smallMarks = ".,·'-_~:;¨´°`";
const _thinMarks = r'+=*^<>()[]{}!?/\|¦÷×±≈≠«»†‡ilrtjfcvxsz17';
const _letterMarks = 'aeoungkhydbpq0235469AEFHKLPRSTUVXYZπ∂∑√∞∫£¥§ß';
const _heavyMarks = r'#@%&$MWNBQ8GD';
const _blockMarks = '█▓▒░▀▄▌▐╬╳═║─│┌┐└┘╱╲';

/// Types one line, with the faults it was born with. None moves a ridge.
class LandscapeTyping {
  LandscapeTyping(
    this.characters,
    this.canvas,
    this.line, {
    required this.place,
    required this.tick,
  }) : stuck = _fault(line, 402, part: 0.3, least: 4, spread: 12),
       smear = _fault(line, 405, part: 0.28, least: 3, spread: 7),
       torn = _fault(line, 401, part: 0.25, least: 6, spread: 16);

  final InkCharacters characters;
  final Canvas canvas;
  final LandscapeLine line;
  final int place;
  final int tick;

  final ({int from, int to}) stuck;
  final ({int from, int to}) smear;
  final ({int from, int to}) torn;

  /// The columns of a fault that [part] of the lines have, none for the front.
  static ({int from, int to}) _fault(
    LandscapeLine line,
    int seed, {
    required double part,
    required int least,
    required int spread,
  }) {
    if (line.isFront || noiseAt(line.step, 1, seed) >= part) {
      return (from: 0, to: 0);
    }
    final from = (noiseAt(line.step, 2, seed) * line.x.length).floor();
    final length = least + (noiseAt(line.step, 3, seed) * spread).floor();
    return (from: from, to: from + length);
  }

  void pass(
    Color ink, {
    Offset offset = Offset.zero,
    bool isSecond = false,
    int weight = 400,
  }) {
    final faded = ink.withValues(alpha: ink.a * 0.8);
    final step = line.step;
    for (var j = step % line.stride; j < line.x.length; j += line.stride) {
      final random = noiseAt(j, step, 450);
      final density = (line.values[j] + (random - 0.5) * 0.1).clamp(0.0, 1.0);
      final isFlat = density < 0.1;
      // Far lines break up, and the flat is typed thinly.
      final far = 1 - line.nearness;
      final missing = (isFlat && !line.isFront ? 0.18 : 0.02) + far * far / 4;
      if (noiseAt(j, step, isSecond ? 441 : 440) < missing) continue;
      final character = _characterAt(j, density, random, isSecond: isSecond);
      // A torn stretch slips sideways only where the ground is flat.
      final slip = isFlat && j >= torn.from && j < torn.to
          ? (noiseAt(step, 4, 401) - 0.5) * 18 * line.scale
          : 0.0;
      final isBlock = character.codeUnitAt(0) >= 0x2500;
      final grows = density > 0.6 && line.nearness > 0.5 ? 1 : 0;
      characters.strike(
        canvas,
        character,
        Offset(line.x[j] + slip, line.base - line.height[j]) + offset,
        isBlock ? line.type * 0.75 : line.type + grows,
        isFlat && !line.isFront ? faded : ink,
        weight: _weightOf(weight + 200 * (density * 2.5).round()),
      );
    }
  }

  static FontWeight _weightOf(int weight) =>
      FontWeight.values[weight.clamp(300, 800) ~/ 100 - 1];

  /// Slopes and tops are typed as such, the rest by how high it stands.
  String _characterAt(
    int j,
    double density,
    double random, {
    required bool isSecond,
  }) {
    final fault = _faultAt(j);
    if (fault != null) return fault;
    final height = line.height;
    final before = height[math.max(0, j - line.stride)];
    final after = height[math.min(height.length - 1, j + line.stride)];
    final slope = (after - before) / line.stride;
    if (slope.abs() > 2.6 * line.scale &&
        random < (line.isFront ? 0.7 : 0.55)) {
      return slope > 0 ? '/' : r'\';
    }
    final isTop = height[j] >= before && height[j] > after;
    if (isTop && height[j] > 5 * line.scale && random < 0.6) return '^';
    return _markAt(j, density, isSecond: isSecond);
  }

  String? _faultAt(int j) {
    if (j >= stuck.from && j < stuck.to) {
      return pickCharacter('0=E#:X/1-%', noiseAt(line.step, 8, 402));
    }
    if (j >= smear.from && j < smear.to) return '░▒▓█▓▒░'[(j - smear.from) % 7];
    return null;
  }

  String _markAt(int j, double density, {required bool isSecond}) {
    final step = line.step;
    final seed = isSecond && noiseAt(j, step, 460) < 0.3 ? 1 : 0;
    // Some marks change from one tick to the next.
    final changes = noiseAt(j * 7 + place, tick, 410 + seed) < 0.1;
    return pickCharacter(
      _marksFor(density, noiseAt(j, step, 430 + seed)),
      noiseAt(j, changes ? tick + 1000 : step, 420 + seed),
    );
  }

  static String _marksFor(double density, double random) {
    if (density < 0.1) {
      return random < 0.6
          ? _smallMarks
          : (random < 0.88 ? _thinMarks : _letterMarks);
    }
    if (density < 0.3) {
      return random < 0.1
          ? _smallMarks
          : (random < 0.68 ? _thinMarks : _letterMarks);
    }
    if (density < 0.6) {
      if (random < 0.15) return _thinMarks;
      if (random < 0.75) return _letterMarks;
      return random < 0.9 ? _heavyMarks : _blockMarks;
    }
    if (random < 0.25) return _letterMarks;
    return random < 0.72 ? _heavyMarks : _blockMarks;
  }
}
