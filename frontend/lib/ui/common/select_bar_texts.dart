import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/reason_line.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// What is [selected], with a tick before it, and the [secondLine] and the
/// [offReason] under it.
///
/// On a wide layout its top is the top of the bar, on a compact one that of the
/// button beside it. Without a [secondLine] it stands beside the middle of that
/// button.
class SelectBarTexts extends StatelessWidget {
  const SelectBarTexts({
    super.key,
    required this.selected,
    required this.secondLine,
    required this.offReason,
    required this.isWide,
  });

  final String selected;
  final String? secondLine;
  final String? offReason;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final (:signTop, :textsTop) = switch ((isWide, secondLine)) {
      (false, null) => (signTop: 12.0, textsTop: 13.0),
      (false, _) => (signTop: 7.0, textsTop: 3.0),
      (true, null) => (signTop: 30.0, textsTop: 30.0),
      (true, _) => (signTop: 16.0, textsTop: 18.0),
    };
    final (:signLeft, :textsAfter) = isWide
        ? (signLeft: 0.0, textsAfter: 40.0)
        : (signLeft: 2.0, textsAfter: 34.0);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(
          child: Container(
            width: signLeft + textsAfter * textScaleOf(context),
            padding: EdgeInsets.only(left: signLeft, top: signTop),
            alignment: Alignment.topLeft,
            child: Sign(.ticked, label: selected, ink: .firstInk),
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: textsTop),
            child: _lines(context.osml),
          ),
        ),
      ],
    );
  }

  Widget _lines(OsmlTokens osml) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: isWide ? 2.5 : 0,
    children: [
      Semantics(
        container: true,
        liveRegion: true,
        child: Text(
          selected,
          style: osml
              .type(isWide ? .title : .body)
              .copyWith(
                color: osml.color(.text),
                fontWeight: const FontWeight(650),
              ),
        ),
      ),
      if (secondLine case final secondLine?)
        Semantics(
          container: true,
          child: Text(
            secondLine,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: osml.type(.detail).copyWith(color: osml.color(.textMuted)),
          ),
        ),
      if (offReason case final reason?) ReasonLine(reason),
    ],
  );
}
