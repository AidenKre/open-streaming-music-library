import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Shows [child] and calls [onTick] at every tick of a ticker that runs for as
/// long as the widget is in the tree.
class Ticking extends StatefulWidget {
  const Ticking({
    super.key,
    required this.onTick,
    this.child = const SizedBox(),
  });

  final VoidCallback onTick;
  final Widget child;

  @override
  State<Ticking> createState() => _TickingState();
}

class _TickingState extends State<Ticking> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => widget.onTick());

  @override
  void initState() {
    super.initState();
    _ticker.start().ignore();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
