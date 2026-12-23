import 'dart:async';

import 'package:flutter/widgets.dart';

import 'ground_print.dart';
import 'layout.dart';
import 'osml_theme.dart';
import 'press.dart';
import 'print_holder.dart';

/// The paper every page stands on: the background colour with fine grain, a few
/// faint streaks and a print in both plate inks along the right edge. On a wide
/// layout there is a grey edge beside that print and a wedge at the left.
///
/// It is opaque, fills the box it is given and takes no press. What scrolls or
/// changes over it does not paint it again.
///
/// It is printed into one image, which is there in the first frame. Grounds of
/// one theme, size and pixel ratio share it, and only the image in use is kept.
/// Another theme prints a new one at once. While the size changes, the old
/// image is stretched over the box; the new one is printed when the size has
/// been the same for 200 milliseconds.
class PageGround extends StatelessWidget {
  const PageGround({super.key});

  @override
  Widget build(BuildContext context) {
    final inks = groundInksOf(context.osml);
    return OsmlLayoutBuilder(
      builder: (_, layout) => _PrintedGround(inks, wide: layout.atLeast(.wide)),
    );
  }
}

class _PrintedGround extends LeafRenderObjectWidget {
  const _PrintedGround(this.inks, {required this.wide});

  final GroundInks inks;
  final bool wide;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGround(
    inks,
    wide: wide,
    pixelRatio: MediaQuery.devicePixelRatioOf(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderGround renderObject,
  ) => renderObject
    ..inks = inks
    ..setSheet(wide: wide, pixelRatio: MediaQuery.devicePixelRatioOf(context));
}

/// What a ground is printed for, beside its inks.
typedef _Sheet = ({Size size, bool wide, double pixelRatio});

class _RenderGround extends RenderBox {
  _RenderGround(this._inks, {required bool wide, required double pixelRatio})
    : _wide = wide,
      _pixelRatio = pixelRatio;

  GroundInks _inks;
  bool _wide;
  double _pixelRatio;

  final _prints = PrintHolder();

  /// What the image that is shown was printed for; null before the first one.
  ({GroundInks inks, _Sheet sheet})? _shown;

  /// Runs while the size, the width class or the pixel ratio may still change.
  Timer? _settling;

  _Sheet get _sheet => (size: size, wide: _wide, pixelRatio: _pixelRatio);

  set inks(GroundInks value) {
    if (value == _inks) return;
    _inks = value;
    markNeedsPaint();
  }

  void setSheet({required bool wide, required double pixelRatio}) {
    if (wide == _wide && pixelRatio == _pixelRatio) return;
    _wide = wide;
    _pixelRatio = pixelRatio;
    _settle();
  }

  void _settle() {
    if (_shown == null) return;
    _settling?.cancel();
    _settling = Timer(const Duration(milliseconds: 200), () {
      if (size.isEmpty || _shown?.sheet == _sheet) return;
      _shown = (inks: _inks, sheet: _sheet);
      markNeedsPaint();
    });
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performResize() {
    super.performResize();
    _settle();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    var shown = _shown;
    if (shown == null || shown.inks != _inks) {
      shown = _shown = (inks: _inks, sheet: _sheet);
    }
    final (:inks, :sheet) = shown;
    final image = _prints.hold(
      shown,
      PageGround,
      () => printImage(
        Offset.zero & sheet.size,
        sheet.pixelRatio,
        (press) => printGround(press, sheet.size, inks, wide: sheet.wide),
      ),
    );
    context.canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      offset & size,
      Paint()..filterQuality = .low,
    );
  }

  @override
  void dispose() {
    _settling?.cancel();
    _prints.dispose();
    super.dispose();
  }
}
