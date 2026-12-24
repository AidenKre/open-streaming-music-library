import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_ground.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/rain_drips.dart';
import 'package:frontend/ui/design/rain_layer.dart';
import 'package:frontend/ui/design/state_after_build.dart';

/// The ground behind the whole frame, with the rain on it. While a panel of
/// [area] is open both are one still picture.
class FrameGround extends StatelessWidget {
  const FrameGround({
    super.key,
    required this.area,
    required this.isRaining,
    required this.edge,
  });

  final PanelArea area;
  final bool isRaining;

  /// How far below the top of the window the rain lands. Null where it falls
  /// out at the foot.
  final double? edge;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return CoveredPage(
      area: area,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const PageGround(),
          RainLayer(
            isFalling: isRaining,
            firstInk: color(.firstInk),
            secondInk: color(.secondInk),
            background: color(.background),
            edge: edge,
          ),
        ],
      ),
    );
  }
}

/// What drips from the edge the rain lands on, over all that stands below it.
/// It takes no press. While a panel of [area] is open it stands still.
class FrameDrips extends StatefulWidget {
  const FrameDrips({super.key, required this.area, required this.isRaining});

  final PanelArea area;
  final bool isRaining;

  @override
  State<FrameDrips> createState() => _FrameDripsState();
}

class _FrameDripsState extends State<FrameDrips> with StateAfterBuild {
  late bool _isCovered;

  @override
  void initState() {
    super.initState();
    widget.area.pageCover.addListener(_followArea);
    _takeCover();
  }

  @override
  void didUpdateWidget(FrameDrips oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.area == oldWidget.area) return;
    oldWidget.area.pageCover.removeListener(_followArea);
    widget.area.pageCover.addListener(_followArea);
    _takeCover();
  }

  @override
  void dispose() {
    widget.area.pageCover.removeListener(_followArea);
    super.dispose();
  }

  void _followArea() => setStateAfterBuild(_takeCover);

  void _takeCover() =>
      _isCovered = widget.area.pageCover.value != PageCover.none;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return TickerMode(
      enabled: !_isCovered,
      child: RainDrips(
        isFalling: widget.isRaining,
        firstInk: color(.firstInk),
        secondInk: color(.secondInk),
        background: color(.background),
      ),
    );
  }
}
