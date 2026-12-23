import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/rough_cut.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The name of the queue with the number of its tracks, which is left out when
/// it is 0 or, as unknown, null.
String queueName(int? count) => switch (count) {
  final count? when count > 0 => '${ShellTab.queue.label} $count',
  _ => ShellTab.queue.label,
};

/// The tabs side by side, 56 pixels high, each a sign over its name. The shown
/// one stands on a slab. A press counts in the upper 44 pixels, and further
/// down where the text is larger.
class FrameTabs extends StatelessWidget {
  const FrameTabs({
    super.key,
    required this.shown,
    required this.queueCount,
    required this.onPress,
  });

  final ShellTab shown;

  /// The number after the name of the queue; none for 0 and for null.
  final int? queueCount;

  final ValueChanged<ShellTab> onPress;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final tab in ShellTab.values)
          Expanded(
            child: SizedBox(
              height: 44 * max(1, MediaQuery.textScalerOf(context).scale(1)),
              child: _Tab(
                sign: _signOf(tab),
                name: _nameOf(tab),
                ink: tab == .queue ? .text : .textMuted,
                isShown: tab == shown,
                onPress: () => onPress(tab),
              ),
            ),
          ),
      ],
    ),
  );

  String _nameOf(ShellTab tab) =>
      tab == .queue ? queueName(queueCount) : tab.label;

  static OsmlSign _signOf(ShellTab tab) => switch (tab) {
    .home => .home,
    .library => .library,
    .search => .searchPage,
    .queue => .queue,
  };
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.sign,
    required this.name,
    required this.ink,
    required this.isShown,
    required this.onPress,
  });

  final OsmlSign sign;
  final String name;

  /// What the sign and the name are in while the tab is not the shown one.
  final OsmlColor ink;

  final bool isShown;
  final VoidCallback onPress;

  static const _slabTurn = -1.5 * pi / 180;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return Pressable(
      onTap: onPress,
      builder: (context, states) => Semantics(
        button: true,
        selected: isShown,
        label: name,
        excludeSemantics: true,
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 1, 4, 0),
            child: _onSlab(
              PressedGround(
                isPressed: states.contains(WidgetState.pressed),
                child: SizedBox(
                  width: 78 * scale,
                  height: 40 * scale,
                  child: _signOverName(context.osml, scale),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Only the slab is turned, [words] stand upright on it.
  Widget _onSlab(Widget words) => !isShown
      ? words
      : Transform.rotate(
          angle: _slabTurn,
          child: Slab(
            ink: .second,
            fine: true,
            nearSecondPrint: true,
            seed: 11,
            child: Transform.rotate(angle: -_slabTurn, child: words),
          ),
        );

  Widget _signOverName(OsmlTokens osml, double scale) {
    final OsmlColor shownInk = isShown ? .textInverse : ink;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 25 * scale,
          child: Center(
            child: Sign(
              sign,
              label: name,
              weight: isShown ? .heavy : .regular,
              ink: shownInk,
            ),
          ),
        ),
        Positioned(
          left: 2,
          right: 2,
          top: 18 * scale,
          height: 22 * scale,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                name,
                maxLines: 1,
                style: osml
                    .type(.detail)
                    .copyWith(
                      fontWeight: isShown
                          ? FontWeight.w700
                          : const FontWeight(320),
                      color: osml.color(shownInk),
                    ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The paper under a bar at the bottom of the window, torn along its top. The
/// tear reaches a few pixels past the top of [child].
class BottomBarGround extends StatelessWidget {
  const BottomBarGround({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return CustomPaint(
      painter: _BottomBarGroundPainter(
        behind: color(.background),
        paper: color(.panel),
        edgeInk: color(.borderStrong),
      ),
      child: child,
    );
  }
}

class _BottomBarGroundPainter extends CustomPainter {
  const _BottomBarGroundPainter({
    required this.behind,
    required this.paper,
    required this.edgeInk,
  });

  final Color behind;
  final Color paper;
  final Color edgeInk;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas
      ..drawRect(
        Rect.fromLTRB(0, -5, size.width, size.height),
        Paint()..color = behind,
      )
      ..drawPath(
        // Its other edges are outside the window.
        cutRoughly(
          Rect.fromLTRB(-8, 0, size.width + 8, size.height + 8),
          seed: 35,
          amplitude: 1.1,
          tornTop: 3,
        ),
        Paint()..color = paper,
      );
    InkMarks(canvas, weight: FontWeight.w400)
      ..strikeLine(
        const MarkLine("^.'`,~v-_", gap: 6, size: 9.5, missing: 0.25),
        const Offset(4, 0),
        Offset(size.width - 4, 0),
        ink: edgeInk,
        seed: 36,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_BottomBarGroundPainter old) =>
      behind != old.behind || paper != old.paper || edgeInk != old.edgeInk;
}
