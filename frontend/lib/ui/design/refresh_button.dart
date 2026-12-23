import 'package:flutter/widgets.dart';

import 'sign.dart';

/// Reads again what a page shows. A square of 44 pixels in a typed frame, with
/// [OsmlSign.refresh] and no word; a screen reader calls it 'Refresh'.
///
/// From a press until [onRefresh] completes it is busy: it takes no press and
/// no focus, and [OsmlSign.pending] stands in the place of its sign. It keeps
/// its size and its place.
class RefreshButton extends StatefulWidget {
  const RefreshButton({
    super.key,
    this.enabled = true,
    required this.onRefresh,
  });

  /// Whether it can be pressed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Called once for each press. An error ends the busy state as a result does,
  /// and goes to [FlutterError.reportError]; what the user is told of it is for
  /// the page to show.
  final Future<void> Function() onRefresh;

  @override
  State<RefreshButton> createState() => _RefreshButtonState();
}

class _RefreshButtonState extends State<RefreshButton> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
