import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The paper of a printed cover that is pasted on the page, and the marks of a
/// careless press on it: the [print] once in each plate ink, a few pixels out
/// of place, and a soft glow. All lie under [child], which draws the print
/// itself.
///
/// It has the size and the presses of [child], and draws nothing while there is
/// no [print]. Beside the cover the two inks lie on the page as other plates
/// do.
class PastedPrint extends SingleChildRenderObjectWidget {
  const PastedPrint({super.key, required this.print, super.child});

  /// Clear where nothing is printed. It may change at any time but while a
  /// frame is painted.
  final ValueListenable<ui.Image?> print;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      throw UnimplementedError();
}
