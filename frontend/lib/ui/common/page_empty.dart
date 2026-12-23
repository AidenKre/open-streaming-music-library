import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'crossed_cover_place.dart';
import 'page_state_buttons.dart';

/// Where the parts of an empty page stand. A button alone is
/// [_Measures.onlyButton] wide, one of several [_Measures.button].
typedef _Measures = ({
  double top,
  double place,
  double belowPlace,
  OsmlType headline,
  double belowHeadline,
  double onlyButton,
  double button,
  double buttonHeight,
});

const _Measures _narrow = (
  top: 64,
  place: 132,
  belowPlace: 33.5,
  headline: .displayCompact,
  belowHeadline: 12,
  onlyButton: double.infinity,
  button: double.infinity,
  buttonHeight: 44,
);
const _Measures _roomy = (
  top: 62,
  place: 200,
  belowPlace: 46.5,
  headline: .displayLarge,
  belowHeadline: 8.5,
  onlyButton: 240,
  button: 220,
  buttonHeight: 48,
);

/// An empty page, as `PageState` describes it.
class PageEmpty extends StatelessWidget {
  const PageEmpty({super.key, required this.status, required this.onAction});

  final EmptyStatus status;
  final ValueChanged<PageAction> onAction;

  /// What an empty page without a message of its own says below its headline.
  String? get _defaultSentence {
    if (status.actions.contains(PageAction.uploadFiles)) {
      return 'Upload files to fill your library.';
    }
    if (status.actions.contains(PageAction.browseServer)) {
      return 'Nothing is downloaded to this device yet.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) => Stack(
      children: [
        ..._smudges(isWide: layout.atLeast(.wide)),
        Align(
          alignment: .topCenter,
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600 + 2 * 16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _content(
                context,
                layout.atLeast(.medium) ? _roomy : _narrow,
              ),
            ),
          ),
        ),
      ],
    ),
  );

  List<Widget> _smudges({required bool isWide}) => isWide
      ? const [
          Positioned(
            left: 180,
            bottom: 18,
            width: 240,
            height: 240,
            child: Smudge(place: Offset(300, 600)),
          ),
          Positioned(
            right: 170,
            top: 80,
            width: 220,
            height: 220,
            child: Smudge(strokes: .slanted),
          ),
        ]
      : const [
          Positioned(
            right: 0,
            bottom: 6,
            width: 180,
            height: 180,
            child: Smudge(),
          ),
        ];

  Widget _content(BuildContext context, _Measures measures) {
    final osml = context.osml;
    final message = status.message;
    final sentence = message ?? _defaultSentence;
    return Column(
      children: [
        SizedBox(height: measures.top),
        CrossedCoverPlace(size: measures.place),
        SizedBox(height: measures.belowPlace),
        if (message == null)
          Display('No music yet', step: measures.headline, textAlign: .center),
        if (sentence != null) ...[
          SizedBox(height: measures.belowHeadline),
          Text(
            sentence,
            textAlign: .center,
            style: osml
                .type(.body)
                .copyWith(color: osml.color(.text), height: 1.545),
          ),
        ],
        if (status.actions.isNotEmpty) ...[
          SizedBox(height: osml.space(.xl)),
          _buttons(measures),
        ],
        SizedBox(height: osml.space(.xl)),
      ],
    );
  }

  Widget _buttons(_Measures measures) {
    final count = status.actions.length;
    // Room for each, and a line of its own for one that needs more.
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: count == 1
            ? measures.onlyButton
            : count * measures.button + (count - 1) * besideStateButtons,
      ),
      child: StateButtons(
        actionButtons(status.actions, onAction: onAction, firstIsPrimary: true),
        minHeight: measures.buttonHeight,
      ),
    );
  }
}
