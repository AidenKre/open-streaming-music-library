import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/lettering.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'page_state_buttons.dart';

/// Where the parts of an error card stand. The mark is at the left of the
/// words, and below the title of a narrow card it is above them. The buttons
/// are [_Measures.aboveButtonsAlone] below a title with no words after it.
typedef _Measures = ({
  EdgeInsets padding,
  Offset mark,
  double markSize,
  double titleLeft,
  double titleSize,
  double titleHeight,
  double aboveButtons,
  double aboveButtonsAlone,
  double leastHeight,
});

const _Measures _narrow = (
  padding: EdgeInsets.fromLTRB(24, 46, 24, 22),
  mark: Offset(24, 29),
  markSize: 64,
  titleLeft: 50,
  titleSize: 15.82,
  titleHeight: 68,
  aboveButtons: 76,
  aboveButtonsAlone: 14,
  leastHeight: 0,
);
const _Measures _roomy = (
  padding: EdgeInsets.fromLTRB(160, 60, 24, 60),
  mark: Offset(60, 34),
  markSize: 110,
  titleLeft: 0,
  titleSize: 18,
  titleHeight: 48,
  aboveButtons: 38,
  aboveButtonsAlone: 0,
  leastHeight: 207,
);

/// What stands on the card of an error: a large '!', the message as its title,
/// the reason where it is known, whether downloaded music still plays, and the
/// buttons.
class ErrorCardContent extends StatelessWidget {
  const ErrorCardContent({
    super.key,
    required this.status,
    required this.isRoomy,
    required this.scrollsTitle,
    required this.onAction,
    required this.onTryAgain,
  });

  final ErrorStatus status;

  /// Whether the card is wide enough for the words to stand beside the mark.
  final bool isRoomy;

  /// Whether a title too long for its line scrolls. Otherwise it is cut, or
  /// wraps where [OsmlMotion] does not allow motion.
  final bool scrollsTitle;

  final ValueChanged<PageAction> onAction;
  final VoidCallback onTryAgain;

  _Measures get _measures => isRoomy ? _roomy : _narrow;

  static const _belowReason = 10.0;

  /// The least room between a title that wraps and the buttons, where no words
  /// stand between them.
  static const _belowWrappedTitle = 14.0;

  bool get _playsOffline => status.actions.contains(PageAction.playOffline);

  bool get _hasWordsBelowTitle => status.reason != null || _playsOffline;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final measures = _measures;
    final reason = status.reason;
    final buttons = [
      if (status.canRetry)
        Button(label: 'Try again', kind: .primary, onTap: onTryAgain),
      ...actionButtons(status.actions, onAction: onAction),
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: measures.leastHeight),
      child: Stack(
        children: [
          Positioned(
            left: measures.mark.dx,
            top: measures.mark.dy,
            child: _FailureMark(size: measures.markSize),
          ),
          Padding(
            padding: measures.padding,
            child: Column(
              crossAxisAlignment: .stretch,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight:
                        measures.titleHeight -
                        (reason == null ? 0 : _belowReason),
                  ),
                  child: _title(context),
                ),
                if (reason != null) ...[
                  _reason(context, reason),
                  const SizedBox(height: _belowReason),
                ],
                if (_playsOffline)
                  Text(
                    isRoomy
                        ? 'Your downloaded music still plays offline.'
                        : 'Downloaded music still plays.',
                    style: osml
                        .type(.body)
                        .copyWith(color: osml.color(.textMuted)),
                  ),
                if (buttons.isNotEmpty) ...[
                  SizedBox(
                    height: _hasWordsBelowTitle
                        ? measures.aboveButtons
                        : measures.aboveButtonsAlone,
                  ),
                  _ButtonsOfCard(buttons, isRoomy: isRoomy),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _reason(BuildContext context, String reason) {
    final osml = context.osml;
    final style = osml.type(.body);
    return Text(
      reason,
      style: style.copyWith(
        color: osml.color(.text),
        height: 20 / style.fontSize!,
      ),
    );
  }

  Widget _title(BuildContext context) {
    final osml = context.osml;
    final wraps = !OsmlMotion.allowedOf(context);
    final style = TextStyle(
      color: osml.color(.error),
      fontSize: _measures.titleSize,
      fontWeight: const FontWeight(650),
    );
    return Padding(
      padding: EdgeInsets.only(
        left: _measures.titleLeft,
        bottom: wraps && !_hasWordsBelowTitle
            ? _belowWrappedTitle - _measures.aboveButtonsAlone
            : 0,
      ),
      child: wraps
          ? Text(status.message, style: osml.type(.title).merge(style))
          : OsmlMotion(
              allowed: scrollsTitle,
              child: Marquee(
                lines: [
                  MarqueeLine(status.message, step: .title, style: style),
                ],
              ),
            ),
    );
  }
}

/// The buttons, equally wide in a narrow card and from the left in a roomy one.
class _ButtonsOfCard extends StatelessWidget {
  const _ButtonsOfCard(this.buttons, {required this.isRoomy});

  final List<Button> buttons;
  final bool isRoomy;

  @override
  Widget build(BuildContext context) => isRoomy
      ? Wrap(
          spacing: 18,
          runSpacing: 8,
          children: [
            for (final button in buttons)
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: button.kind == .primary ? 170 : 190,
                  minHeight: 46,
                ),
                child: button,
              ),
          ],
        )
      : StateButtons(buttons, minHeight: 44);
}

/// A large '!', printed twice. A screen reader skips it.
class _FailureMark extends StatelessWidget {
  const _FailureMark({required this.size});

  /// Its size next to text of the plain size, with which it grows.
  final double size;

  static const _step = OsmlType.displayPlayer;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(
          textScaleOf(context) * size / context.osml.type(_step).fontSize!,
        ),
      ),
      child: Lettering(
        '!',
        step: _step,
        ink: context.osml.color(.error),
        print: .twiceWide,
      ),
    ),
  );
}
