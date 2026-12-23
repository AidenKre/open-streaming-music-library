import 'package:flutter/widgets.dart';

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
    this.edge,
  });

  /// Without rain the layer is empty. It goes on where it stopped.
  final bool isFalling;

  final Color firstInk;
  final Color secondInk;

  /// How far below the top of the layer the rain lands, on what stands in front
  /// of it there. Null where it falls out at the foot.
  final double? edge;

  @override
  State<RainLayer> createState() => _RainLayerState();
}

class _RainLayerState extends State<RainLayer> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
