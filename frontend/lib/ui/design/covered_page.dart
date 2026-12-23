import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show PaintingContextCallback;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'panel_area.dart';

/// Shows [child], and while a panel of [area] is open one still picture of it,
/// as [PanelArea.pageCover] says. The frame puts it around all that lies behind
/// a panel, but not around its bar.
///
/// The picture is made when the first panel opens and again when the size
/// changes. Behind it [child] keeps its state, takes no press, is hidden from
/// a screen reader and has its tickers off.
class CoveredPage extends StatefulWidget {
  const CoveredPage({super.key, required this.area, required this.child});

  final PanelArea area;
  final Widget child;

  @override
  State<CoveredPage> createState() => _CoveredPageState();
}

class _CoveredPageState extends State<CoveredPage> {
  final _snapshot = SnapshotController();
  final _painter = _PicturePainter();
  PageCover _cover = PageCover.none;

  @override
  void initState() {
    super.initState();
    widget.area.pageCover.addListener(_followArea);
    _takeCover();
  }

  @override
  void didUpdateWidget(CoveredPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.area == oldWidget.area) return;
    oldWidget.area.pageCover.removeListener(_followArea);
    widget.area.pageCover.addListener(_followArea);
    _takeCover();
  }

  @override
  void dispose() {
    widget.area.pageCover.removeListener(_followArea);
    _snapshot.dispose();
    _painter.dispose();
    super.dispose();
  }

  /// Panels enter and leave while the tree is built, when [setState] is
  /// refused.
  void _followArea() {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      scheduler.addPostFrameCallback((_) {
        if (mounted) setState(_takeCover);
      });
    } else {
      setState(_takeCover);
    }
  }

  void _takeCover() {
    _cover = widget.area.pageCover.value;
    _snapshot.allowSnapshotting = _cover != PageCover.none;
    _painter.isBlurred = _cover == PageCover.blurred;
  }

  @override
  Widget build(BuildContext context) {
    final isCovered = _cover != PageCover.none;

    return TickerMode(
      enabled: !isCovered,
      child: ExcludeSemantics(
        excluding: isCovered,
        child: IgnorePointer(
          ignoring: isCovered,
          child: SnapshotWidget(
            controller: _snapshot,
            painter: _painter,
            autoresize: true,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Draws the picture of a page, sharp or blurred. The blurred one is made once
/// for each picture.
class _PicturePainter extends SnapshotPainter {
  /// The standard deviation of the blur, in logical pixels.
  static const _deviation = 3.0;

  bool _isBlurred = false;
  set isBlurred(bool value) {
    if (value == _isBlurred) return;
    _isBlurred = value;
    notifyListeners();
  }

  ({ui.Image source, ui.Image image})? _blurred;

  @override
  void paint(
    PaintingContext context,
    Offset offset,
    Size size,
    PaintingContextCallback painter,
  ) {
    _dropBlurred();
    painter(context, offset);
  }

  @override
  void paintSnapshot(
    PaintingContext context,
    Offset offset,
    Size size,
    ui.Image image,
    Size sourceSize,
    double pixelRatio,
  ) => context.canvas.drawImageRect(
    _isBlurred ? _blurredOf(image, pixelRatio) : image,
    Offset.zero & sourceSize,
    offset & size,
    Paint()..filterQuality = FilterQuality.medium,
  );

  ui.Image _blurredOf(ui.Image image, double pixelRatio) {
    if (_blurred case final blurred? when blurred.source == image) {
      return blurred.image;
    }
    _dropBlurred();
    final made = _blur(image, _deviation * pixelRatio);
    _blurred = (source: image, image: made);
    return made;
  }

  /// [image] with its edges kept: beyond them the blur reads the edge itself.
  static ui.Image _blur(ui.Image image, double deviation) {
    final recorder = ui.PictureRecorder();
    final blur = ui.ImageFilter.blur(
      sigmaX: deviation,
      sigmaY: deviation,
      tileMode: TileMode.clamp,
    );
    Canvas(recorder).drawImage(image, Offset.zero, Paint()..imageFilter = blur);
    final picture = recorder.endRecording();
    final blurred = picture.toImageSync(image.width, image.height);
    picture.dispose();
    return blurred;
  }

  void _dropBlurred() {
    _blurred?.image.dispose();
    _blurred = null;
  }

  @override
  void dispose() {
    _dropBlurred();
    super.dispose();
  }

  @override
  bool shouldRepaint(_PicturePainter oldPainter) => true;
}
