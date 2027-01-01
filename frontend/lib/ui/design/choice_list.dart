import 'package:flutter/widgets.dart';

import 'arrow_keys.dart';
import 'box.dart';
import 'osml_theme.dart';
import 'pressable.dart';
import 'pressed_ground.dart';
import 'pressed_slab.dart';
import 'sign.dart';
import 'slab.dart';
import 'spaced_capitals.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// One row of a [ChoiceList].
class Choice<T extends Object> {
  const Choice(
    this.value, {
    required this.title,
    required this.detail,
    this.mark,
  }) : assert(title != '', 'A choice needs a title.');

  /// What [ChoiceList.onChosen] reports for it. No two choices of a list have
  /// the same.
  final T value;

  /// '320 kbps'.
  final String title;

  /// The line under the title: 'AAC · 144 MB an hour'.
  final String detail;

  /// A word at the right end of the title's line, drawn in capitals: 'In use'.
  /// Any choice can have it, chosen or not.
  final String? mark;
}

/// Framed rows below each other, of which one can be chosen: it is a printed
/// slab with a tick at the left.
///
/// It shows what [chosen] says, and a press only reports.
///
/// It is as wide as the room it is given. A row is 48 pixels high and 6 from
/// the next one. It grows with its words, which break their lines before they
/// reach the mark or the edge. The words begin 54 pixels from the left in every
/// row, ticked or not.
///
/// With the focus on a choice, the up and down arrow keys move it to the next
/// one and choose nothing; at both ends it stays.
///
/// A screen reader finds a group of radio buttons, each named by its title,
/// detail and mark, a line for each, and with its place as the value:
/// '2 of 5'.
class ChoiceList<T extends Object> extends StatelessWidget {
  const ChoiceList({
    super.key,
    required this.choices,
    required this.chosen,
    required this.onChosen,
  });

  final List<Choice<T>> choices;

  /// The value of the chosen one, null while none is.
  final T? chosen;

  /// Called with the value of another choice than the [chosen] one.
  final ValueChanged<T> onChosen;

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: ArrowKeys(
      axis: Axis.vertical,
      child: Semantics(
        role: .radioGroup,
        container: true,
        explicitChildNodes: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 6,
          children: [
            for (final (index, choice) in choices.indexed)
              _buildRow(index, choice, isChosen: choice.value == chosen),
          ],
        ),
      ),
    ),
  );

  Widget _buildRow(int index, Choice<T> choice, {required bool isChosen}) {
    final Choice(:title, :detail, :mark) = choice;
    return Pressable(
      onTap: () {
        if (!isChosen) onChosen(choice.value);
      },
      builder: (_, states) => Semantics(
        inMutuallyExclusiveGroup: true,
        checked: isChosen,
        // VoiceOver says nothing of a checked part in a group.
        selected: isChosen,
        label: [title, detail, ?mark].join('\n'),
        value: '${index + 1} of ${choices.length}',
        excludeSemantics: true,
        child: _onGround(
          _ChoiceFace(choice, isChosen: isChosen),
          index: index,
          isChosen: isChosen,
          states: states,
        ),
      ),
    );
  }

  Widget _onGround(
    Widget face, {
    required int index,
    required bool isChosen,
    required Set<WidgetState> states,
  }) {
    final isPressed = states.contains(WidgetState.pressed);
    if (isChosen) {
      return PressedSlab(isPressed: isPressed, seed: 22, child: face);
    }
    return Box(
      marks: .twice,
      color: .borderStrong,
      // Each frame picks its marks with eight seeds.
      seed: 8 * index,
      child: PressedGround(isPressed: isPressed, child: face),
    );
  }
}

/// The words of a choice, with the tick of the chosen one.
class _ChoiceFace extends StatelessWidget {
  const _ChoiceFace(this.choice, {required this.isChosen});

  final Choice<Object> choice;
  final bool isChosen;

  /// What the title and the tick, the detail and the mark are in.
  ({OsmlColor strong, OsmlColor weak, OsmlColor mark}) get _inks => isChosen
      ? (strong: .textInverse, weak: .textInverse, mark: .textInverse)
      : (strong: .text, weak: .textMuted, mark: .firstInk);

  /// How thick the title and the mark are.
  FontWeight get _heavy => isChosen ? OsmlWeight.onSlab : FontWeight.w600;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final body = osml.type(.body);
    return Stack(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(54, 4, 16, 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: 1,
              children: [
                _titleAndMark(osml),
                _type(
                  osml,
                  choice.detail,
                  body.copyWith(
                    fontWeight: isChosen ? OsmlWeight.medium : OsmlWeight.quiet,
                  ),
                  _inks.weak,
                ),
              ],
            ),
          ),
        ),
        if (isChosen)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 56,
            child: Center(
              child: _type(
                osml,
                OsmlSign.boxTick,
                body.copyWith(
                  fontSize: osml.typeSize(.tick),
                  fontWeight: FontWeight.w800,
                ),
                _inks.strong,
              ),
            ),
          ),
      ],
    );
  }

  Widget _titleAndMark(OsmlTokens osml) => Row(
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    spacing: osml.space(.sm),
    children: [
      Expanded(
        child: _type(
          osml,
          choice.title,
          osml.type(.title).copyWith(fontWeight: _heavy),
          _inks.strong,
        ),
      ),
      if (choice.mark case final mark?)
        _type(
          osml,
          mark.toUpperCase(),
          SpacedCapitals.styleOf(osml).copyWith(fontWeight: _heavy),
          _inks.mark,
        ),
    ],
  );

  Widget _type(OsmlTokens osml, String text, TextStyle style, OsmlColor ink) {
    final inked = style.copyWith(color: osml.color(ink));
    return isChosen ? SlabLabel(text, style: inked) : Text(text, style: inked);
  }
}
