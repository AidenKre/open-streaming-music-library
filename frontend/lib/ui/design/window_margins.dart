import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// What a part over the page keeps clear of at the edges of [window]: the safe
/// area, and at the bottom the highest of that, the on-screen keyboard and a
/// bar of [barHeight], which reaches down to the edge itself.
EdgeInsets windowMargins(MediaQueryData window, {double barHeight = 0}) =>
    window.padding.copyWith(
      bottom: [
        barHeight,
        window.padding.bottom,
        window.viewInsets.bottom,
      ].reduce(math.max),
    );
