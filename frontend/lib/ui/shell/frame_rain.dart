import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_ground.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/rain_drips.dart';
import 'package:frontend/ui/design/rain_layer.dart';
import 'package:frontend/ui/design/state_after_build.dart';
import 'package:frontend/ui/session/session_host.dart';

/// Whether nothing lies over the route that [context] is on, nor over the
/// session host that the route is in.
bool _isInFront(BuildContext context) =>
    (ModalRoute.isCurrentOf(context) ?? true) &&
    SessionHost.isInFrontOf(context);

/// The ground behind the whole frame, with the rain on it. While a panel of
/// [area] is open both are one still picture. The rain also rests while
/// anything lies over the route that this is on, or over the whole app.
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
    return TickerMode(
      enabled: _isInFront(context),
      child: CoveredPage(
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
      ),
    );
  }
}

/// What drips from the edge the rain lands on, over all that stands below it.
/// It takes no press. While a panel of [area] is open, or anything lies over
/// the route that this is on or over the whole app, it stands still.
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
  Listenable get followed => widget.area.pageCover;

  @override
  void takeFollowed() =>
      _isCovered = widget.area.pageCover.value != PageCover.none;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return TickerMode(
      enabled: !_isCovered && _isInFront(context),
      child: RainDrips(
        isFalling: widget.isRaining,
        firstInk: color(.firstInk),
        secondInk: color(.secondInk),
        background: color(.background),
      ),
    );
  }
}
