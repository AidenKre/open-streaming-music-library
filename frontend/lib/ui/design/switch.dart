import 'package:flutter/widgets.dart';

import 'button.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'reason_line.dart';
import 'sign.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

const _boxSize = 20.0;

/// The room between the sides of the box, a little less than a letter.
const _boxInside = 11.4;

/// Where the tick lies, from its second print in the middle of the box.
const _tickShift = Offset(-1.3, -1);

/// Stronger than that of a [Sign], as in the drawing.
const _secondPrintOpacity = 0.8;

/// Turns one thing on or off: at the left a tick box and its word, '[√] On' or
/// '[ ] Off'. It is equally large in both, so its box stays where it is.
///
/// It shows what [isOn] says, and a press only reports. While it is pressed it
/// is tinted. One that cannot be changed has a faint box, and a fainter word
/// than one that can. A screen reader finds a switch named [label] that is on
/// or off.
class Switch extends StatelessWidget {
  const Switch({
    super.key,
    required this.label,
    required this.isOn,
    required this.onChanged,
    this.enabled = true,
    this.lockedBecause,
  }) : assert(lockedBecause != '', 'A locked switch says why.');

  /// What it turns on: 'Rediscover'. It is spoken and not drawn.
  final String label;
  final bool isOn;

  /// Called with the other state than [isOn].
  final ValueChanged<bool> onChanged;

  /// Whether it can be changed. One that cannot takes no press and no focus.
  final bool enabled;

  /// Why it cannot be changed, a sentence in a line below it; null while it is
  /// not locked. A locked one takes no press and no focus either.
  final String? lockedBecause;

  @override
  Widget build(BuildContext context) {
    final reason = lockedBecause;
    final canChange = enabled && reason == null;

    return OsmlTextScaleCap(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Pressable(
            enabled: canChange,
            onTap: () => onChanged(!isOn),
            builder: (_, states) => Semantics(
              label: label,
              toggled: isOn,
              excludeSemantics: true,
              child: PressedGround(
                isPressed: states.contains(WidgetState.pressed),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: Button.leastSize.height,
                  ),
                  child: _BoxAndWord(isOn: isOn, canChange: canChange),
                ),
              ),
            ),
          ),
          if (reason != null) ReasonLine(reason),
        ],
      ),
    );
  }
}

class _BoxAndWord extends StatelessWidget {
  const _BoxAndWord({required this.isOn, required this.canChange});

  final bool isOn;
  final bool canChange;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final OsmlColor frameInk;
    if (!canChange) {
      frameInk = .border;
    } else {
      frameInk = isOn ? .firstInk : .borderStrong;
    }
    final OsmlColor wordInk;
    if (isOn) {
      wordInk = canChange ? .text : .textMuted;
    } else {
      wordInk = canChange ? .textMuted : .textDisabled;
    }
    final ink = osml.color(wordInk);

    final frameStyle = osml
        .type(.body)
        .copyWith(fontSize: _boxSize, color: osml.color(frameInk));
    Widget printTick(Color color) => Text(
      OsmlSign.boxTick,
      style: frameStyle.copyWith(fontWeight: FontWeight.w800, color: color),
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: osml.space(.sm),
      children: [
        Stack(
          alignment: Alignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: _boxInside * textScaleOf(context),
              children: [
                Text(OsmlSign.boxLeft, style: frameStyle),
                Text(OsmlSign.boxRight, style: frameStyle),
              ],
            ),
            if (isOn) ...[
              if (canChange)
                printTick(
                  osml.color(.secondInk).withValues(alpha: _secondPrintOpacity),
                ),
              Transform.translate(offset: _tickShift, child: printTick(ink)),
            ],
          ],
        ),
        Text(
          // As long as 'Off', so that both take the same room.
          isOn ? 'On ' : 'Off',
          style: osml
              .type(.body)
              .copyWith(
                fontWeight: isOn ? FontWeight.w600 : FontWeight.w400,
                color: ink,
              ),
        ),
      ],
    );
  }
}
