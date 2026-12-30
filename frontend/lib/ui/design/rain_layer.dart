import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'rain_clock.dart';
import 'rain_marks.dart';
import 'rain_painter.dart';
import 'rainfall.dart';

/// Rain that falls slowly over the whole of its box, for the ground behind a
/// page. It draws ten frames a second in a layer of its own.
///
/// Where [TickerMode] is off, as behind an open panel, and while the app is in
/// the background, it stands still and asks for no frame. It goes on where it
/// stopped.
class RainLayer extends StatefulWidget {
  const RainLayer({
    super.key,
    required this.isFalling,
    required this.firstInk,
    required this.secondInk,
    required this.background,
    this.edge,
  });

  /// Without rain the layer is empty.
  final bool isFalling;

  final Color firstInk;
  final Color secondInk;

  /// The colour of the page, which says how much ink a mark needs to be seen.
  final Color background;

  /// How far below the top of the layer the rain lands, on what stands in front
  /// of it there. Null where it falls out at the foot.
  final double? edge;

  @override
  State<RainLayer> createState() => _RainLayerState();
}

class _RainLayerState extends State<RainLayer> with RainClock {
  final _inkCharacters = InkCharacters();

  @override
  bool get isFalling => widget.isFalling;

  @override
  void dispose() {
    _inkCharacters.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size.infinite,
      painter: widget.isFalling
          ? _RainLayerPainter(
              time: rainTime,
              edge: widget.edge,
              inkCharacters: _inkCharacters,
              firstInk: widget.firstInk,
              secondInk: widget.secondInk,
              background: widget.background,
            )
          : null,
    ),
  );
}

class _RainLayerPainter extends RainPainter {
  _RainLayerPainter({
    required this.time,
    required this.edge,
    required super.inkCharacters,
    required super.firstInk,
    required super.secondInk,
    required super.background,
  }) : super(repaint: time);

  final ValueListenable<Duration> time;
  final double? edge;

  Rainfall? _rain;

  @override
  Iterable<RainMark> marksOn(Size size) {
    var rain = _rain;
    if (rain == null || rain.page != size) {
      rain = _rain = Rainfall(size, leastInk: leastInk, edge: edge);
    }
    return [
      for (final drop in rain.dropsAt(time.value)) ...drop,
      ...rain.waterAt(time.value),
    ];
  }

  @override
  bool shouldRepaint(_RainLayerPainter oldDelegate) =>
      super.shouldRepaint(oldDelegate) || edge != oldDelegate.edge;
}
