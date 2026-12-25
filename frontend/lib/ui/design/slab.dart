import 'dart:math';

import 'package:flutter/widgets.dart';

import 'noise.dart';
import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The ink of the second print of a [Slab]; [plain] has none.
enum SlabInk { first, second, plain }

/// The printed ground of what is primary or chosen: typed characters in the
/// colour of the text, struck over one another until they close, and under
/// them a second print in [ink], out of register.
///
/// It is as large as [child], which stands on it. The second print and the
/// worn edges reach past that, are not clipped and take no room and no press.
///
/// Text in [child] whose style names no colour is in the inverse text colour,
/// with a rim of the slab's paper round each letter that keeps it readable. A
/// style that names a colour or shadows of its own loses that. The rim is as
/// wide as body text needs; text of another size is a [SlabLabel].
///
/// The slab is printed once into an image. Equal slabs share it, and it is
/// disposed when the last of them goes or changes.
class Slab extends StatelessWidget {
  const Slab({
    super.key,
    this.ink = .first,
    this.fine = false,
    this.nearSecondPrint = false,
    this.isFaint = false,
    this.seed = 0,
    required this.child,
  });

  final SlabInk ink;

  /// Whether the characters are the smaller ones. Those of a slab lower than
  /// 36 pixels always are.
  final bool fine;

  /// Whether the second print stands 3 pixels to the right and below, for a
  /// small slab, and not 5, for one as large as a button.
  final bool nearSecondPrint;

  /// Whether it stands back a little towards the page, for one of many that lie
  /// on covers. A [SlabLabel] is not made for it.
  final bool isFaint;

  /// Wears the edges in another way, so that slabs side by side differ.
  final int seed;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final paper = isFaint
        ? Color.lerp(osml.color(.text), osml.color(.background), 0.2)!
        : osml.color(.text);
    final label = osml.color(.textInverse);
    final second = switch (ink) {
      .first => osml.color(.firstInk),
      .second => osml.color(.secondInk),
      .plain => null,
    };
    final shift = nearSecondPrint ? const Offset(3, 3) : const Offset(5, 5);
    return PrintedBox(
      look: (Slab, paper, label, second, shift, fine, seed),
      plates: (size) => [
        Plate(
          area: (Offset.zero & size).inflate(12),
          draw: (press) {
            final type = _SlabType(
              press,
              size,
              typeSize: fine || size.height < 36 ? 9.4 : 11,
              seed: seed,
            );
            if (second != null) type.rows(second, shift: shift);
            type.closed(Color.lerp(paper, label, 0.16)!);
            type.rows(paper);
          },
        ),
      ],
      child: DefaultTextStyle.merge(
        style: TextStyle(
          color: label,
          shadows: _rim(context, osml.type(.body), paper: paper),
        ),
        child: child,
      ),
    );
  }
}

/// Turns a small [Slab] a little, so that it lies crooked.
class SlabTurn extends StatelessWidget {
  const SlabTurn({super.key, required this.child}) : _angle = _crooked;

  /// Turns what stands on such a slab upright again.
  const SlabTurn.back({super.key, required this.child}) : _angle = -_crooked;

  static const _crooked = -1.5 * pi / 180;

  final double _angle;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      Transform.rotate(angle: _angle, child: child);
}

/// Text on a [Slab], with a rim that grows with letters above the body size.
class SlabLabel extends StatelessWidget {
  const SlabLabel(this.text, {super.key, this.style});

  final String text;

  /// Merged into the style that the slab gives its text.
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(this.style);
    return Text(
      text,
      style: style.copyWith(
        shadows: _rim(context, style, paper: context.osml.color(.text)),
      ),
    );
  }
}

/// Flat [paper] round each letter of a text in [style], on ground that is
/// calmed a little further out.
List<Shadow> _rim(
  BuildContext context,
  TextStyle style, {
  required Color paper,
}) {
  final bodySize = context.osml.type(.body).fontSize!;
  final size = MediaQuery.textScalerOf(
    context,
  ).scale(style.fontSize ?? bodySize);
  final width = 1.8 * max(1, size / bodySize);
  return [
    Shadow(color: paper, blurRadius: 5),
    for (final (radius, steps) in [(width, 12), (width / 2, 6)])
      for (var step = 0; step < steps; step++)
        Shadow(
          color: paper,
          offset: Offset.fromDirection(2 * pi * step / steps, radius),
        ),
  ];
}

/// Types the prints of a slab of a [size].
class _SlabType {
  const _SlabType(
    this._press,
    this._size, {
    required double typeSize,
    required int seed,
  }) : _typeSize = typeSize,
       _seed = seed;

  final Press _press;
  final Size _size;
  final double _typeSize;
  final int _seed;

  /// Rows of characters fitted to the slab, with a few missing at its sides. A
  /// row is about 0.74 of the type size high and a character 0.63 wide, so that
  /// they touch.
  void rows(Color color, {Offset shift = Offset.zero}) {
    final rows = max(2, (_size.height / (_typeSize * 0.74)).round());
    final columns = max(2, (_size.width / (_typeSize * 0.63)).round());
    for (var row = 0; row < rows; row++) {
      for (var column = 0; column < columns; column++) {
        final atSide =
            row == 0 || column == 0 || row == rows - 1 || column == columns - 1;
        final character = _characterAt(column, row, atSide: atSide);
        if (character == null) continue;
        final at = Offset(
          (column + 0.5) * _size.width / columns,
          (row + 0.5) * _size.height / rows,
        );
        _type(character, at + shift, _typeSize, color);
      }
    }
  }

  /// Three in a hundred at the sides are worn: a third of these to ':', a third
  /// to "'" and a third to nothing. Of all others every 13th is a '='.
  String? _characterAt(int column, int row, {required bool atSide}) {
    if (atSide) {
      final worn = noiseAt(column * 31 + 7, row * 17 + 3, _seed + 2);
      if (worn < 0.009) return ':';
      if (worn < 0.018) return "'";
      if (worn < 0.03) return null;
    }
    return (column * 5 + row * 8 + _seed) % 13 == 0 ? '=' : '#';
  }

  /// Characters struck over one another until no ground shows between them,
  /// with a worn edge.
  void closed(Color color) {
    const step = Size(2.3, 2.6);
    final slab = Offset.zero & _size;
    // Filled as far out as a label can stand: how much ground the characters
    // leave differs between systems.
    final middle = slab.deflate(min(5, _size.shortestSide / 2));
    _press.canvas.drawRect(middle, Paint()..color = color);
    for (var row = 0; row * step.height < _size.height; row++) {
      for (var column = 0; column * step.width < _size.width; column++) {
        final at = Offset(
          (column + 0.5) * step.width,
          (row + 0.5) * step.height,
        );
        if (middle.contains(at) || _depthAt(at) < 3) continue;
        _type('#MW8'[(column * 7 + row * 3) % 4], at, 9.6, color);
      }
    }
  }

  /// How far inside the worn edge [at] is.
  double _depthAt(Offset at) {
    final wear = _size.shortestSide < 46 ? 1.4 : 2.6;
    final noise =
        smoothNoiseAt(at.dx / 8 + _seed * 1.7, at.dy / 6, 300 + _seed) - 0.5;
    final fromSides = min(at.dx, _size.width - at.dx) + noise * wear;
    final fromEnds = min(at.dy, _size.height - at.dy) + noise * wear * 0.6;
    return min(fromSides, fromEnds);
  }

  void _type(String character, Offset at, double size, Color color) =>
      _press.type(character, at, size: size, weight: 800, color: color);
}
