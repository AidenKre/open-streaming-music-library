import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';

import 'playing_bars.dart';
import 'row_buttons.dart';
import 'row_words.dart';
import 'track_row.dart';
import 'track_row_parts.dart';
import 'track_row_words.dart';

/// All that [row] says from its title on, in two lines. On a wide layout, and
/// in a row with a number and a cover, a part of it stands beside them at the
/// right.
class TrackRowLines extends StatelessWidget {
  const TrackRowLines(
    this.row, {
    super.key,
    required this.isWide,
    required this.isActive,
  });

  final TrackRow row;
  final bool isWide;

  /// Whether a pointer or the focus is on the row.
  final bool isActive;

  /// As in a queue. There is little room beside the lines, so the states of the
  /// track stand in the second one.
  bool get _hasNumberAndCover => row.number != null && row.cover != null;

  static const _numberWidth = 32.0;

  /// Whether the number stands before the title in its line.
  bool get _beginsWithNumber =>
      !isWide && row.number != null && row.cover == null;

  List<RowWord> get _secondLine => [
    if (isWide) ...[
      if (row.artist case final artist?) RowWord(artist),
      if (row.album case final album?) RowWord(album),
    ] else if (row.artist ?? row.album case final name?)
      RowWord(name),
    if (_hasNumberAndCover)
      ...row.states()
    else if (!isWide) ...[
      if (row.detail case final detail?) RowWord(detail),
      if (row.lengthText case final length?) RowWord(length),
      if (row.isPlaying && row.cover == null) const RowWord('Playing'),
      ...row.states(),
    ],
  ];

  List<RowWord> get _besideLines => [
    if (isWide || _hasNumberAndCover) ...[
      if (row.detail case final detail?) RowWord(detail),
      if (!_hasNumberAndCover) ...row.states(),
      if (row.isPlaying && !_hasNumberAndCover)
        const RowWord('Playing', ink: .firstInk, weight: FontWeight(650))
      else if (row.lengthText case final length?)
        RowWord(length),
    ],
  ];

  /// The part of the room that the title of a compact row may take at the plain
  /// text size. The rest stays empty.
  double get _titleShare {
    if (isWide || _hasNumberAndCover) return 1;
    if (row.cover != null) return 0.77;
    return row.number == null || row.tickBox != null ? 0.585 : 0.515;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, open) => _words(context, open.maxWidth),
          ),
        ),
        if (isWide && row.hasActions)
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 0.65 * room.maxWidth),
            child: RowActionButtons(
              row.actions,
              isShown: isActive,
              isSmall: false,
            ),
          ),
      ],
    ),
  );

  /// The lines and what stands beside them, which gets at most 60% of [width].
  /// Where that is too little for all of it, Download is left out.
  Widget _words(BuildContext context, double width) {
    final link = isWide && row.offersDownload ? _linkWidth(context) : 0.0;
    final hasLink = link > 0 && link + _leastBeside <= 0.6 * width;
    final beside = 0.6 * width - (hasLink ? link : 0);
    return Row(
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_beginsWithNumber)
                TrackRowPart(
                  row,
                  child: TrackRowNumber(row, width: _numberWidth),
                ),
              Expanded(child: _lines(_titleWidth(context, width))),
            ],
          ),
        ),
        if (hasLink)
          Padding(
            padding: const EdgeInsets.only(left: _gap, right: 6),
            child: RowLink(
              label: row.downloadLabel,
              sign: .download,
              onTap: () => row.onDownload!(row.id),
            ),
          ),
        if (beside >= _leastBeside)
          TrackRowPart(
            row,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: beside),
              child: _beside(),
            ),
          ),
      ],
    );
  }

  static const _gap = 12.0;

  /// Below this, nothing of use fits beside the lines.
  static const _leastBeside = 60.0;

  double _linkWidth(BuildContext context) =>
      _gap +
      6 +
      typedWidth(
        context,
        RowLink.spanOf(context.osml, row.downloadLabel, .download),
      );

  double _titleWidth(BuildContext context, double room) {
    final scale = MediaQuery.textScalerOf(context).scale(1);
    return math.min(1, _titleShare * scale) *
        (_beginsWithNumber ? room - _numberWidth : room);
  }

  Widget _lines(double titleWidth) {
    final second = _secondLine;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: row.cover != null && row.number == null ? 2.5 : 0.5,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: titleWidth),
          child: TrackRowTitle(row, scrolls: isActive || row.isPlaying),
        ),
        if (second.isNotEmpty)
          TrackRowPart(
            row,
            child: RowWords(
              second,
              step: .detail,
              ink: row.isPlaying && !isWide ? .firstInk : .textMuted,
              explanation: isWide && !_hasNumberAndCover
                  ? null
                  : row.codecExplanation,
            ),
          ),
      ],
    );
  }

  Widget _beside() {
    final words = _besideLines;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (words.isNotEmpty) const SizedBox(width: _gap),
        if (row.isPlaying) ...[
          const PlayingBars(),
          SizedBox(width: words.isEmpty ? 3 : 11),
        ],
        if (words.isNotEmpty)
          Flexible(
            child: RowWords(
              words,
              explanation: isWide && !_hasNumberAndCover
                  ? row.codecExplanation
                  : null,
            ),
          ),
      ],
    );
  }
}
