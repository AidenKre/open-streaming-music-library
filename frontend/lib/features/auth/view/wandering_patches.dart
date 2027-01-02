import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/smudge.dart';

const _loop = Duration(seconds: 8);

/// How far a patch goes from its place to either side, and up and down.
const _reach = Size(70, 46);

/// One patch: where the middle of its loop stands on a page of a size, how far
/// its blobs reach and where in the loop it starts.
typedef _Patch = ({
  SmudgeShape shape,
  Offset Function(Size page) middle,
  double radius,
  double lead,
});

final _compact = <_Patch>[
  (
    shape: .signInTop,
    middle: (_) => const Offset(60, 150),
    radius: 80,
    lead: 0.34,
  ),
  (
    shape: .signInFoot,
    middle: (page) => Offset(page.width - 60, page.height - 84),
    radius: 100,
    lead: 0.51,
  ),
];

final _wide = <_Patch>[
  (
    shape: .signInTop,
    middle: (page) => Offset(page.width - 160, 200),
    radius: 120,
    lead: 0.34,
  ),
  (
    shape: .signInFoot,
    middle: (page) => Offset(180, page.height - 160),
    radius: 130,
    lead: 0.51,
  ),
];

/// Two patches of toner that wander slowly round a loop of 8 seconds while
/// their squares shimmer, and stand still where motion is off.
class WanderingPatches extends StatelessWidget {
  const WanderingPatches({super.key, required this.isWide});

  final bool isWide;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: LayoutBuilder(
      builder: (_, room) => MotionClock(
        builder: (_, time) => _Patches(
          time,
          page: room.biggest,
          patches: isWide ? _wide : _compact,
        ),
      ),
    ),
  );
}

class _Patches extends StatelessWidget {
  const _Patches(this.time, {required this.page, required this.patches});

  final ValueListenable<Duration> time;
  final Size page;
  final List<_Patch> patches;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: time,
    builder: (_, passed, _) {
      final phase =
          passed.inMicroseconds % _loop.inMicroseconds / _loop.inMicroseconds;
      return Stack(
        children: [for (final patch in patches) _placed(patch, phase)],
      );
    },
  );

  Widget _placed(_Patch patch, double phase) {
    final (:shape, :middle, :radius, :lead) = patch;
    final angle = 2 * math.pi * (phase + lead);
    final at = middle(page);
    return Positioned(
      left: at.dx - radius,
      top: at.dy - radius,
      width: 2 * radius,
      height: 2 * radius,
      // Moving paints the held image elsewhere and lays nothing out.
      child: Transform.translate(
        offset: Offset(
          _reach.width * math.cos(angle),
          _reach.height * math.sin(angle + 1),
        ),
        child: Smudge(shape: shape, phase: phase),
      ),
    );
  }
}
