import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/view/visualizer_landscape.dart';
import 'package:frontend/features/player/view/visualizer_line.dart';
import 'package:frontend/features/player/view/visualizer_typing.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/noise.dart';
import 'package:frontend/ui/design/tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The mountain lines: one surface, pitch across and time into the depth, cut
/// a step apart and typed.
class LandscapePainter extends CustomPainter {
  LandscapePainter({
    required this.levels,
    required this.positionNow,
    required this.size,
    required this.tokens,
    required this.characters,
    required this.words,
    required Listenable time,
  }) : super(repaint: time);

  final LevelBuffer levels;
  final Duration Function() positionNow;
  final LandscapeSize size;
  final OsmlTokens tokens;
  final InkCharacters characters;

  /// What some of the far lines have typed into them.
  final List<String> words;

  @override
  void paint(Canvas canvas, Size area) {
    final position = positionNow();
    final columns = (area.width / size.column).floor();
    final lines = [
      for (final cut in landscapeCuts(
        levels,
        position,
        lines: size.lines,
        columns: columns,
      ))
        LandscapeLine(cut, size, area),
    ];
    // Which of the marks that change now and then stand now.
    final tick = position.inMilliseconds ~/ 100;
    for (var place = lines.length - 1; place >= 0; place--) {
      final line = lines[place];
      _hide(canvas, line, area);
      _type(canvas, line, place, tick);
      if (place > 0) _thread(canvas, lines[place - 1], line);
    }
  }

  /// A line's whole face, down to the foot, hides what is behind it.
  void _hide(Canvas canvas, LandscapeLine line, Size area) {
    final foot = area.height + 2;
    final face = Path()..moveTo(line.x.first - 3, foot);
    for (var j = 0; j < line.x.length; j++) {
      face.lineTo(line.x[j], line.base - line.height[j] + 1.5 * line.scale);
    }
    face
      ..lineTo(line.x.last + 3, foot)
      ..close();
    canvas.drawPath(face, Paint()..color = tokens.color(.background));
  }

  /// Nearer is brighter. Of four lines one is blue, then mauve, blue, mauve.
  void _type(Canvas canvas, LandscapeLine line, int place, int tick) {
    final typing = LandscapeTyping(
      characters,
      canvas,
      line,
      place: place,
      tick: tick,
      strayInk: tokens.color(.text),
      words: words,
    );
    if (line.isFront) {
      typing
        ..pass(
          tokens.color(.secondInkPlate).withValues(alpha: size.plateStrength),
          offset: size.plate,
          isSecond: true,
        )
        ..pass(tokens.color(.text), weight: 500);
      return;
    }
    final strength = line.strength;
    final isNear = line.nearness > 0.5;
    final slip = (noiseAt(line.step, 7, 404) - 0.5) * 3 * line.scale;
    switch (line.step % 4) {
      case 0:
        typing.pass(
          tokens
              .color(.firstInk)
              .withValues(alpha: math.min(1, strength + 0.125)),
          weight: 500,
        );
      case 1 || 3:
        typing.pass(
          tokens
              .color(isNear ? .secondInk : .secondInkPlate)
              .withValues(alpha: strength),
          offset: Offset(slip, 0),
        );
      default:
        typing.pass(
          tokens
              .color(isNear ? .firstInk : .firstInkPlate)
              .withValues(alpha: strength),
        );
    }
  }

  /// A typed thread from each crest of the line in [front] back to the same
  /// crest of [behind].
  void _thread(Canvas canvas, LandscapeLine front, LandscapeLine behind) {
    final reach = math.max(2, (0.035 * behind.x.length).round());
    final ink = tokens.color(.text).withValues(alpha: behind.threadStrength);
    void mark(String character, Offset at, double size) => characters.strike(
      canvas,
      character,
      at,
      size,
      ink,
      weight: FontWeight.w800,
    );
    for (final crest in behind.crests) {
      mark('^', behind.topOf(crest), behind.typeSize + 1);
    }
    for (final crest in front.crests) {
      final near = [
        for (final other in behind.crests)
          if ((other - crest).abs() <= reach) other,
      ]..sort((a, b) => (a - crest).abs().compareTo((b - crest).abs()));
      if (near.isEmpty) continue;
      final from = front.topOf(crest);
      final way = behind.topOf(near.first) - from;
      final count = math.max(
        1,
        (way.distance / (0.62 * behind.typeSize + 1.5)).round(),
      );
      final isSteep = way.dx.abs() < 0.45 * way.dy.abs();
      for (var i = 0; i < count; i++) {
        final character = isSteep
            ? pickCharacter(':¦|!:', noiseAt(crest + i, behind.step, 510))
            : (way.dx * way.dy < 0 ? '/' : r'\');
        mark(
          character,
          from + way * ((i + 0.5) / count),
          behind.typeSize + 0.5,
        );
      }
    }
  }

  @override
  bool shouldRepaint(LandscapePainter old) =>
      levels != old.levels ||
      size != old.size ||
      tokens != old.tokens ||
      !listEquals(words, old.words);
}
