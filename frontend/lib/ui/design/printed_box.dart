import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'press.dart';
import 'print_holder.dart';

/// One image of a [PrintedBox].
class Plate {
  const Plate({
    required this.area,
    this.shift = Offset.zero,
    this.frame = 0,
    this.blend = .srcOver,
    required this.draw,
  });

  /// What is printed, from the top left corner of the box; it may reach past
  /// the box.
  final Rect area;

  /// How far the finished image is moved.
  final Offset shift;

  /// Which of the images of a plate that changes this is: the part of a turn,
  /// from 0 to 1, that it shows.
  final double frame;

  /// How the image is laid over what is under it.
  final BlendMode blend;

  final void Function(Press press) draw;
}

/// The [Plate.frame] at [phase] of a loop that holds [turns]: the nearest of
/// eight steps, and 0 for a plate without a phase.
double frameAt(double? phase, {required int turns}) {
  const steps = 8;
  return phase == null ? 0 : (phase * turns * steps).round() % steps / steps;
}

/// How far a plate stands from its middle at [phase] of a loop in which it goes
/// once round an ellipse. It is [ahead] of the phase by an angle.
Offset slideAt(double phase, {required double ahead, required Size radii}) =>
    Offset.fromDirection(
      2 * pi * (phase % 1) + ahead,
    ).scale(radii.width, radii.height);

/// Lays [plates] under [child] and has its size. What reaches past that is not
/// clipped, and only [child] takes presses.
class PrintedBox extends SingleChildRenderObjectWidget {
  const PrintedBox({
    super.key,
    required this.look,
    this.phase,
    required this.plates,
    super.child = const SizedBox.expand(),
  });

  /// All that [plates] depends on but the size and the [phase]. Boxes with an
  /// equal look share their images, so it names the part too.
  final Record look;

  /// The place in a loop. It may choose the frame and the shift of a plate, not
  /// what a frame shows.
  final double? phase;

  /// The plates of a box of a size, the lowest first.
  final List<Plate> Function(Size size) plates;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderPrintedBox(
    look: look,
    phase: phase,
    pixelRatio: MediaQuery.devicePixelRatioOf(context),
    plates: plates,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderPrintedBox renderObject,
  ) => renderObject.update(
    look: look,
    phase: phase,
    pixelRatio: MediaQuery.devicePixelRatioOf(context),
    plates: plates,
  );
}

class RenderPrintedBox extends RenderProxyBox {
  RenderPrintedBox({
    required Record look,
    required double? phase,
    required double pixelRatio,
    required List<Plate> Function(Size size) plates,
  }) : _look = look,
       _phase = phase,
       _pixelRatio = pixelRatio,
       _plates = plates;

  Record _look;
  double? _phase;
  double _pixelRatio;
  List<Plate> Function(Size size) _plates;

  final _prints = PrintHolder();

  void update({
    required Record look,
    required double? phase,
    required double pixelRatio,
    required List<Plate> Function(Size size) plates,
  }) {
    if ((look, phase, pixelRatio) == (_look, _phase, _pixelRatio)) return;
    _look = look;
    _phase = phase;
    _pixelRatio = pixelRatio;
    _plates = plates;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final plates = size.isEmpty ? const <Plate>[] : _plates(size);
    if (plates.isEmpty) _prints.dispose();
    for (final (index, plate) in plates.indexed) {
      _lay(context.canvas, offset, index, plate);
    }
    super.paint(context, offset);
  }

  void _lay(Canvas canvas, Offset offset, int index, Plate plate) {
    final image = _prints.hold(
      (_look, size, _pixelRatio),
      (index, plate.frame),
      () => printImage(plate.area, _pixelRatio, plate.draw),
    );
    final pixels = Size(image.width.toDouble(), image.height.toDouble());
    // On whole pixels the characters stay sharp.
    final corner = (offset + plate.shift + plate.area.topLeft) * _pixelRatio;
    final onPixel = Offset(
      corner.dx.roundToDouble(),
      corner.dy.roundToDouble(),
    );
    canvas.drawImageRect(
      image,
      Offset.zero & pixels,
      onPixel / _pixelRatio & pixels / _pixelRatio,
      Paint()
        ..blendMode = plate.blend
        ..filterQuality = .low,
    );
  }

  @override
  void dispose() {
    _prints.dispose();
    super.dispose();
  }
}
