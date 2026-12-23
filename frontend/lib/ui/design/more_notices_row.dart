import 'package:flutter/widgets.dart';

import 'box.dart';
import 'dismiss_button.dart';
import 'notice_banner.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

/// The row below a [NoticeBanner] that stands for the notices it hides:
/// '+ 2 more notifications >', with an x of its own at the right end.
///
/// All of it but the x is one press target. Where the words do not fit in one
/// line it says '2 more'. It is as wide as its parent makes it and 44 pixels
/// high, in a target of 48. The frame has wide gaps; the [OsmlSign.add] is in
/// [OsmlColor.secondInk] and the [OsmlSign.forward] in [OsmlColor.firstInk].
///
/// A screen reader hears '2 more notifications' as a button, also where the
/// words are short, and the x as 'Dismiss 2 more notifications'.
class MoreNoticesRow extends StatelessWidget {
  const MoreNoticesRow({
    super.key,
    required this.count,
    required this.onTap,
    required this.onDismiss,
  }) : assert(count > 0, 'The row stands for at least one notice.');

  /// How many notices it stands for.
  final int count;

  /// Called for a press on the row.
  final VoidCallback onTap;

  /// Called for a press on the x.
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final all = '$count more notification${count == 1 ? '' : 's'}';
    return OsmlTextScaleCap(
      child: Row(
        children: [
          Expanded(
            child: Pressable(
              onTap: onTap,
              builder: (_, states) => Semantics(
                button: true,
                label: all,
                excludeSemantics: true,
                child: _framed(
                  PressedGround(
                    isPressed: states.contains(WidgetState.pressed),
                    child: _RowFace(words: all, fewerWords: '$count more'),
                  ),
                ),
              ),
            ),
          ),
          DismissButton(label: 'Dismiss $all', onTap: onDismiss),
        ],
      ),
    );
  }

  /// [face] in a frame that goes on round the x beside it.
  Widget _framed(Widget face) => Stack(
    clipBehavior: Clip.none,
    children: [
      face,
      Positioned(
        left: 0,
        top: 0,
        bottom: 0,
        right: -DismissButton.targetSize.width,
        child: const Box(marks: .broken, seed: 78, child: SizedBox.expand()),
      ),
    ],
  );
}

/// The signs and the [words] of the row, or [fewerWords] where those do not fit
/// in one line.
class _RowFace extends StatelessWidget {
  const _RowFace({required this.words, required this.fewerWords});

  final String words;
  final String fewerWords;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 44),
    child: Padding(
      padding: const EdgeInsets.only(left: 4, right: 14),
      child: Row(
        children: [
          SizedBox(
            width: 36,
            child: Center(
              child: Sign(.add, label: words, ink: .secondInk),
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              heightFactor: 1,
              child: LayoutBuilder(builder: _buildWords),
            ),
          ),
          SizedBox(width: context.osml.space(.sm)),
          Sign(.forward, label: words, size: .small, ink: .firstInk),
        ],
      ),
    ),
  );

  Widget _buildWords(BuildContext context, BoxConstraints constraints) {
    final osml = context.osml;
    final style = osml
        .type(.body)
        .copyWith(fontWeight: const FontWeight(560), color: osml.color(.text));
    final line = TextPainter(
      text: TextSpan(text: words, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final fits = line.width <= constraints.maxWidth;
    line.dispose();
    return Text(fits ? words : fewerWords, style: style);
  }
}
