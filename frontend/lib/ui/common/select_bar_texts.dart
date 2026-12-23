import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// What is [selected], with a tick before it and the [secondLine] under it.
///
/// On a wide layout its top is the top of the bar, on a compact one that of the
/// button beside it. Without a [secondLine] it stands beside the middle of that
/// button.
class SelectBarTexts extends StatelessWidget {
  const SelectBarTexts({
    super.key,
    required this.selected,
    required this.secondLine,
    required this.isWide,
  });

  final String selected;
  final String? secondLine;
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final (:sign, :texts) = switch ((isWide, secondLine)) {
      (false, null) => (sign: 12.0, texts: 13.0),
      (false, _) => (sign: 7.0, texts: 3.0),
      (true, null) => (sign: 30.0, texts: 30.0),
      (true, _) => (sign: 16.0, texts: 18.0),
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
            padding: EdgeInsets.only(left: signLeft, top: sign),
            alignment: Alignment.topLeft,
            child: Sign(.ticked, label: selected, ink: .firstInk),
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(top: texts),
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
    ],
  );
}
