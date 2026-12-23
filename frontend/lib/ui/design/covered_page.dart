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
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
