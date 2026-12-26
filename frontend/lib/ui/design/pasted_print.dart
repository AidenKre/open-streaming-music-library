import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'cover_print_job.dart';
import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The paper of a printed cover that is pasted on the page, and the marks of a
/// careless press on it: the [print] once in each plate ink, a few pixels out
/// of place, and a soft glow. All lie under [child], which draws the print
/// itself.
///
/// It has the size and the presses of [child], and draws nothing while there is
/// no [print]. Beside the cover the two inks lie on the page as other plates
/// do.
///
/// The marks are drawn once into an image, or into two where the page is light.
class PastedPrint extends SingleChildRenderObjectWidget {
  const PastedPrint({super.key, required this.print, super.child});

  /// Clear where nothing is printed. It may change at any time but while a
  /// frame is painted.
  final ValueListenable<ui.Image?> print;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderPastedPrint(
    print,
    _inksIn(context),
    MediaQuery.devicePixelRatioOf(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderPastedPrint renderObject,
  ) => renderObject.change(
    print,
    _inksIn(context),
    MediaQuery.devicePixelRatioOf(context),
  );
}

/// The two plate inks, and how they are laid on the page.
typedef PastedInks = ({Color first, Color second, BlendMode onPage});

PastedInks _inksIn(BuildContext context) => (
  first: context.osml.color(.firstInkPlate),
  second: context.osml.color(.secondInkPlate),
  onPage: overprintOn(context.osml.color(.background)),
);

class RenderPastedPrint extends RenderPrintedBox {
  RenderPastedPrint(this._print, this._inks, this._ratio)
    : super(
        look: _lookOf(_print.value, _inks),
        phase: null,
        pixelRatio: _ratio,
        plates: _platesOf(_print.value, _inks),
      );

  ValueListenable<ui.Image?> _print;
  PastedInks _inks;
  double _ratio;

  void change(ValueListenable<ui.Image?> print, PastedInks inks, double ratio) {
    if (print != _print && attached) {
      _print.removeListener(_takePrint);
      print.addListener(_takePrint);
    }
    _print = print;
    _inks = inks;
    _ratio = ratio;
    _takePrint();
  }

  void _takePrint() => update(
    look: _lookOf(_print.value, _inks),
    phase: null,
    pixelRatio: _ratio,
    plates: _platesOf(_print.value, _inks),
  );

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _print.addListener(_takePrint);
    _takePrint();
  }

  @override
  void detach() {
    _print.removeListener(_takePrint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_print.value != null) {
      context.canvas.drawRect(
        _paperOf(offset & size),
        Paint()..color = coverPaper,
      );
    }
    super.paint(context, offset);
  }
}

Record _lookOf(ui.Image? print, PastedInks inks) => (PastedPrint, print, inks);

/// The paper stands out a little from under the cover.
Rect _paperOf(Rect cover) => cover.inflate(1);

List<Plate> Function(Size size) _platesOf(ui.Image? print, PastedInks inks) =>
    (size) {
      if (print == null) return const [];
      final cover = Offset.zero & size;
      final paper = _paperOf(cover);
      // As far as the prints are shifted.
      final reach = cover.inflate(5);

      void onPaper(Press press) {
        _shifted(press, print, cover, inks, blend: .screen);
        press.layer(
          strength: 0.28,
          blend: .screen,
          blur: 1.2,
          draw: () => _strike(press, print, cover, Paint()),
        );
      }

      return switch (inks.onPage) {
        .screen => [Plate(area: reach, blend: .screen, draw: onPaper)],
        final onPage => [
          Plate(
            area: reach,
            blend: onPage,
            draw: (press) {
              press.canvas.clipRect(paper, clipOp: ui.ClipOp.difference);
              _shifted(press, print, cover, inks, blend: onPage);
            },
          ),
          Plate(area: paper, blend: .screen, draw: onPaper),
        ],
      };
    };

/// The [print] once in each ink, out of place.
void _shifted(
  Press press,
  ui.Image print,
  Rect cover,
  PastedInks inks, {
  required BlendMode blend,
}) {
  for (final (ink, shift, strength) in [
    (inks.first, const Offset(4.8, 3.6), 0.75),
    (inks.second, const Offset(-3.6, 4.8), 0.6),
  ]) {
    _strike(
      press,
      print,
      cover.shift(shift),
      Paint()
        ..color = const Color(0xFF000000).withValues(alpha: strength)
        ..colorFilter = ColorFilter.mode(ink, .srcIn)
        ..blendMode = blend,
    );
  }
}

void _strike(Press press, ui.Image print, Rect at, Paint paint) =>
    press.canvas.drawImageRect(
      print,
      Offset.zero & Size(print.width.toDouble(), print.height.toDouble()),
      at,
      paint..filterQuality = .medium,
    );
