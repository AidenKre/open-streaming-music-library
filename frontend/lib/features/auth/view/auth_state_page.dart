import 'package:flutter/widgets.dart';
import 'package:frontend/features/auth/view/auth_card.dart';
import 'package:frontend/features/auth/view/auth_columns.dart';
import 'package:frontend/features/auth/view/auth_text.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/button_lines.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

/// What a reset deletes from this device.
const _deleted = [
  'the local library database',
  'downloaded tracks',
  'caches, the queue and playback state',
  'saved settings',
];

/// Where the card and what is on it stand, as drawn.
typedef _Measures = ({
  double top,

  /// The least one of a card that offers a reset. Any other is as high as what
  /// it says.
  double height,
  EdgeInsets inCard,
  OsmlType titleStep,
  OsmlType headingStep,
  OsmlType itemStep,
  double belowTitle,
  double aboveItems,
  double betweenItems,
  double bulletColumn,
  FontWeight bulletWeight,
});

const _compactSide = 18.0;
const _compactTop = 34.0;
const _compactBottom = 20.0;
const _wideSide = 40.0;

/// Less than [_wideSide], so that the buttons stand where they are drawn.
const _wideEnd = 36.0;
const _wideTop = 40.0;
const _wideBottom = 40.0;
const _bulletIndent = 6.0;

const _Measures _onCompact = (
  top: 150,
  height: 520,
  inCard: EdgeInsets.fromLTRB(
    _compactSide,
    _compactTop,
    _compactSide,
    _compactBottom,
  ),
  titleStep: .displaySmall,
  headingStep: .body,
  itemStep: .detail,
  belowTitle: 14,
  aboveItems: 16,
  betweenItems: 12,
  bulletColumn: 24,
  bulletWeight: FontWeight.w800,
);

const _Measures _onWide = (
  top: 110,
  height: 500,
  inCard: EdgeInsets.fromLTRB(_wideSide, _wideTop, _wideEnd, _wideBottom),
  titleStep: .displayEmptyCompact,
  headingStep: .title,
  itemStep: .body,
  belowTitle: 16,
  aboveItems: 14,
  betweenItems: 25,
  bulletColumn: 32,
  bulletWeight: FontWeight.w400,
);

/// A state around sign-in on its card: what it says, what a reset deletes where
/// it offers one, and what can be done about it.
class AuthStatePage extends StatelessWidget {
  const AuthStatePage({
    super.key,
    required this.title,
    required this.message,
    this.deletionLead,
    this.footnote,
    this.buttons = const [],
  });

  final String title;
  final String message;

  /// Above what a reset deletes; null where none is offered.
  final String? deletionLead;
  final String? footnote;

  /// The main one last.
  final List<Button> buttons;

  /// The least room beside the card and below it.
  static const _sides = 10.0;
  static const _below = 16.0;
  static const _aboveButtons = 24.0;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final measures = layout.atLeast(.medium) ? _onWide : _onCompact;
      return Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(_sides, measures.top, _sides, _below),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AuthColumns.cardWidth),
            child: AuthCard.tapedAcross(
              padding: measures.inCard,
              minHeight: deletionLead == null ? 0 : measures.height,
              child: _content(context, layout, measures),
            ),
          ),
        ),
      );
    },
  );

  Widget _content(
    BuildContext context,
    OsmlLayout layout,
    _Measures measures,
  ) => Column(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Display(title, step: measures.titleStep),
          SizedBox(height: measures.belowTitle),
          AuthText(message),
          if (deletionLead case final lead?)
            ..._deletion(context, measures, lead),
          if (footnote case final footnote?) ...[
            const SizedBox(height: 36),
            AuthText.quiet(footnote, height: 1.5),
          ],
        ],
      ),
      if (buttons.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: _aboveButtons),
          child: ButtonLines(
            shareWidth: !layout.atLeast(.medium),
            spacing: layout.responsive(compact: 10, medium: 14),
            minHeight: 48,
            children: buttons,
          ),
        ),
    ],
  );

  List<Widget> _deletion(
    BuildContext context,
    _Measures measures,
    String lead,
  ) => [
    const SizedBox(height: 16),
    Text(
      lead,
      style: context.osml
          .type(measures.headingStep)
          .copyWith(
            color: context.osml.color(.error),
            fontWeight: OsmlWeight.strong,
          ),
    ),
    SizedBox(height: measures.aboveItems),
    for (final (index, item) in _deleted.indexed)
      Padding(
        padding: EdgeInsets.only(top: index == 0 ? 0 : measures.betweenItems),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: measures.bulletColumn,
              child: Padding(
                padding: const EdgeInsets.only(left: _bulletIndent),
                child: Text(
                  '·',
                  style: context.osml
                      .type(measures.itemStep)
                      .copyWith(
                        color: context.osml.color(.text),
                        fontWeight: measures.bulletWeight,
                      ),
                ),
              ),
            ),
            Expanded(child: AuthText(item, step: measures.itemStep)),
          ],
        ),
      ),
  ];
}
