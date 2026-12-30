import 'dart:async';

import 'package:flutter/widgets.dart';

extension SlideToStart on ScrollController {
  /// Slides the list back to its start. Does nothing while no list has this.
  void slideToStart() {
    if (!hasClients) return;
    unawaited(
      animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      ),
    );
  }
}
