import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'crossed_cover_place.dart';
import 'page_state_buttons.dart';
import 'smudged_column.dart';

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
  belowPlace: 34.1,
  headline: .displayEmptyCompact,
  belowHeadline: 14,
  onlyButton: double.infinity,
  button: double.infinity,
  buttonHeight: 44,
);
const _Measures _roomy = (
  top: 62,
  place: 200,
  belowPlace: 47.5,
  headline: .displayEmpty,
  belowHeadline: 12.7,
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
    builder: (context, layout) => SmudgedColumn(
      smudges: _smudges(isWide: layout.atLeast(.wide)),
      child: _content(context, layout.atLeast(.medium) ? _roomy : _narrow),
    ),
  );

  List<Positioned> _smudges({required bool isWide}) => isWide
      ? const [
          Positioned(
            left: 180,
            bottom: 18,
            width: 240,
            height: 240,
            child: Smudge(place: Offset(300, 600)),
          ),
          // Beside the column also where a docked queue narrows the page.
          Positioned(
            left: 0,
            right: 0,
            top: 80,
            height: 220,
            child: Center(child: _SmudgeBesideColumn()),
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

/// A smudge whose middle is 360 pixels to the right of its own place.
class _SmudgeBesideColumn extends StatelessWidget {
  const _SmudgeBesideColumn();

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: const Offset(360, 0),
    child: const SizedBox.square(
      dimension: 220,
      child: Smudge(strokes: .slanted),
    ),
  );
}
