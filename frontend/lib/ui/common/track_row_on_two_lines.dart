import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import 'row_lines.dart';
import 'row_words.dart';
import 'track_row.dart';
import 'track_row_parts.dart';
import 'track_row_words.dart';

/// All that [row] says from its title on, in two lines. On a wide layout, and
/// in a row with a number and a cover, a part of it stands beside them at the
/// right.
class TrackRowOnTwoLines extends StatelessWidget {
  const TrackRowOnTwoLines(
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

  /// Whether the states of the track stand beside the lines.
  bool get _hasStatesBeside => isWide && !_hasNumberAndCover;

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
      ...row.states(isBrief: !isWide)
    else if (!isWide) ...[
      if (row.detail case final detail?) RowWord(detail),
      if (row.lengthText case final length?) RowWord(length),
      if (row.isPlaying && row.cover == null) const RowWord('Playing'),
      ...row.states(isBrief: true),
    ],
  ];

  List<RowWord> get _besideLines => [
    if (isWide || _hasNumberAndCover) ...[
      if (row.detail case final detail?) RowWord(detail),
      if (!_hasNumberAndCover)
        ...row.states(isBrief: true, savedWord: 'Downloaded'),
      if (row.isPlaying && !_hasNumberAndCover)
        RowWord.playing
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
  Widget build(BuildContext context) => LinesBesideActions(
    lines: (context, room) => _words(context, room.now),
    actions: isWide && row.hasActions ? row.actions : const [],
    areActionsShown: isActive,
  );

  /// The lines and what stands beside them, which gets only a part of
  /// [width]. Where that is too little for all of it, Download is left out.
  Widget _words(BuildContext context, double width) {
    final downloadWidth = isWide && row.offersDownload
        ? BesideLines.gap +
              TrackRowDownload(row).widthAt(context) +
              _afterDownload
        : 0.0;
    final beside = _beside;
    final room = BesideLines.largestShare * width;
    final hasDownload =
        downloadWidth > 0 &&
        downloadWidth + math.max(_leastBeside, beside.widthAt(context)) <= room;
    final besideWidth = room - (hasDownload ? downloadWidth : 0);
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
        if (hasDownload)
          Padding(
            padding: const EdgeInsets.only(
              left: BesideLines.gap,
              right: _afterDownload,
            ),
            child: TrackRowDownload(row),
          ),
        if (besideWidth >= _leastBeside)
          TrackRowPart(
            row,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: besideWidth),
              child: beside,
            ),
          ),
      ],
    );
  }

  static const _afterDownload = 6.0;

  /// Below this, nothing of use fits beside the lines.
  static const _leastBeside = 60.0;

  double _titleWidth(BuildContext context, double room) {
    final scale = textScaleOf(context);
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
              explanation: _hasStatesBeside ? null : row.codecExplanation,
            ),
          ),
      ],
    );
  }

  /// Whether the moving bars stand beside the lines. A compact row without a
  /// cover is marked as playing by its ground and its words alone.
  bool get _hasBars => row.isPlaying && (isWide || row.cover != null);

  /// All that stands beside the lines but Download.
  BesideLines get _beside => BesideLines(
    _besideLines,
    hasBars: _hasBars,
    hasGap: _besideLines.isNotEmpty,
    explanation: _hasStatesBeside ? row.codecExplanation : null,
  );
}
