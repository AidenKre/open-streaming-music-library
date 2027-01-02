import 'package:flutter/widgets.dart';
import 'package:frontend/features/duplicates/duplicates_viewmodel.dart';
import 'package:frontend/features/duplicates/view/duplicates_measures.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/tokens.dart';

/// Which pair this is and how sure the match is, with the way to the others.
/// On compact it also names the track; on wide the copies do.
class DuplicatePairHead extends StatelessWidget {
  const DuplicatePairHead(
    this.state,
    this.commands, {
    super.key,
    required this.pair,
    required this.coverArtId,
    required this.measures,
  });

  final DuplicatesState state;
  final DuplicatesCommands commands;
  final DuplicatePair pair;
  final int? coverArtId;
  final DuplicatesMeasures measures;

  static const _wideTextTop = 14.0;
  static const _wideTextLeft = 2.0;
  static const _compactBelow = 10.0;

  /// 'Pair 1 of 2', without the number of pairs while that is not known.
  String get _place => [
    'Pair',
    formatCount(state.position!),
    if (state.count case final count?) ...['of', formatCount(count)],
  ].join(' ');

  @override
  Widget build(BuildContext context) => measures == .wide
      ? _wide(context)
      : Padding(
          padding: const EdgeInsets.only(bottom: _compactBelow),
          child: _compact(context),
        );

  Widget _wide(BuildContext context) => Padding(
    padding: EdgeInsets.only(
      left: measures.panelLeft,
      right: measures.panelRight,
    ),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(
        crossAxisAlignment: .start,
        spacing: context.osml.space(.sm),
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(
                top: _wideTextTop,
                left: _wideTextLeft,
              ),
              child: SpacedCapitals(
                [_place, pair.badge].join(' · '),
                ink: .secondInk,
              ),
            ),
          ),
          ..._ways(),
        ],
      ),
    ),
  );

  Widget _compact(BuildContext context) {
    final osml = context.osml;
    final detail = osml.type(.detail).copyWith(color: osml.color(.textMuted));
    final [previous, next] = _ways();
    return Padding(
      padding: EdgeInsets.only(
        left: measures.headLeft,
        right: measures.headRight,
      ),
      child: Row(
        crossAxisAlignment: .start,
        children: [
          SizedBox.square(
            dimension: DuplicatesMeasures.headCover,
            child: ItemCover(child: Cover(coverArtId)),
          ),
          SizedBox(width: osml.space(.sm)),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: osml.space(.xxs)),
              child: Column(
                crossAxisAlignment: .start,
                spacing: osml.space(.xxs),
                children: [
                  Text(
                    pair.a.title,
                    style: osml
                        .type(.body)
                        .copyWith(
                          fontWeight: OsmlWeight.strong,
                          color: osml.color(.text),
                        ),
                  ),
                  Text('$_place · ${pair.a.artist}', style: detail),
                  Text(
                    pair.badge,
                    style: detail.copyWith(color: osml.color(.secondInk)),
                  ),
                ],
              ),
            ),
          ),
          previous,
          SizedBox(width: osml.space(.sm)),
          next,
        ],
      ),
    );
  }

  List<Widget> _ways() => [
    SizedBox.square(
      dimension: Button.leastSize.width,
      child: Button.signOnly(
        sign: .back,
        label: 'Previous pair',
        enabled: state.canGoPrevious,
        onTap: commands.pressPrevious,
      ),
    ),
    SizedBox.square(
      dimension: Button.leastSize.width,
      child: Button.signOnly(
        sign: .forward,
        label: 'Next pair',
        enabled: state.canGoNext,
        isBusy: state.moreStatus is LoadingStatus,
        onTap: commands.pressNext,
      ),
    ),
  ];
}
