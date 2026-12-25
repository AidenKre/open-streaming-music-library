import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/typed_width.dart';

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
  /// track stand in the second one. On a wide layout the names give way to
  /// them.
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
    if (_hasNumberAndCover && !isWide)
      ...row.states(isBrief: true)
    else if (!isWide) ...[
      if (row.detail case final detail?) RowWord(detail),
      if (row.lengthText case final length?) RowWord(length),
      if (row.isPlaying && row.cover == null) const RowWord('Playing'),
      ...row.states(isBrief: true),
    ],
  ];

  /// The words that the names in the second line give way to, wherever
  /// [_besideLines] stand.
  List<RowWord> get _statesBelow =>
      isWide && _hasNumberAndCover ? row.states() : const [];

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
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, whole) {
      final download = _downloadIn(context, whole.maxWidth);
      return LinesBesideActions(
        lines: (context, room) => _words(context, room, download),
        actions: isWide && row.hasActions ? row.actions : const [],
        areActionsShown: isActive,
        leastLinesWidth:
            _leastLines +
            _barsBeside.widthAt(context) +
            (download == null ? 0 : _widthOf(context, download)),
      );
    },
  );

  /// Download as it stands beside the lines of a row [width] pixels wide where
  /// the other words are in the second line: without its sign. Null where that
  /// leaves too little for the lines even at rest.
  TrackRowDownload? _downloadIn(BuildContext context, double width) {
    if (!isWide || !row.offersDownload) return null;
    final download = TrackRowDownload(row, hasSign: false);
    final below = typedWidth(
      context,
      RowWords.spanOf(context.osml, [
        ..._statesBelow,
        ..._besideLines,
      ], step: .detail),
    ).ceilToDouble();
    final left =
        width - _widthOf(context, download) - _barsBeside.widthAt(context);
    return left >= math.max(_leastLinesAtRest, below) ? download : null;
  }

  /// The lines and what stands beside them. On a wide layout [_besideLines]
  /// stand there where they have room also beside the actions, and else in the
  /// second line, so that nothing changes when the actions come. There,
  /// Download is drawn as [narrowDownload].
  Widget _words(
    BuildContext context,
    LinesRoom room,
    TrackRowDownload? narrowDownload,
  ) {
    final besideWidth = _beside.widthAt(context);
    final wideDownload = isWide && row.offersDownload
        ? TrackRowDownload(row)
        : null;
    bool fits(double width) =>
        width <= BesideLines.largestShare * room.atRest &&
        room.besideActions((open) => width + _leastLines <= open);
    final hasRoomForAll =
        wideDownload != null &&
        fits(
          _widthOf(context, wideDownload) + math.max(_leastBeside, besideWidth),
        );
    final download = hasRoomForAll ? wideDownload : narrowDownload;
    final areBeside =
        hasRoomForAll || !isWide || (download == null && fits(besideWidth));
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
              Expanded(
                child: _lines(
                  _titleWidth(context, room.now),
                  below: areBeside ? const [] : _besideLines,
                ),
              ),
            ],
          ),
        ),
        if (download != null)
          Padding(
            padding: const EdgeInsets.only(
              left: BesideLines.gap,
              right: _afterDownload,
            ),
            child: download,
          ),
        TrackRowPart(
          row,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isWide ? room.now : BesideLines.largestShare * room.now,
            ),
            child: areBeside ? _beside : _barsBeside,
          ),
        ),
      ],
    );
  }

  static const _afterDownload = 6.0;

  static double _widthOf(BuildContext context, TrackRowDownload download) =>
      BesideLines.gap + download.widthAt(context) + _afterDownload;

  /// Kept for the words beside the lines where Download stands there too.
  static const _leastBeside = 60.0;

  /// What the actions leave to the lines, and what Download leaves to them
  /// while there are none.
  static const _leastLines = 60.0;
  static const _leastLinesAtRest = 100.0;

  double _titleWidth(BuildContext context, double room) {
    final scale = textScaleOf(context);
    return math.min(1, _titleShare * scale) *
        (_beginsWithNumber ? room - _numberWidth : room);
  }

  /// The title, and the second line with [_statesBelow] and the words [below]
  /// at its end.
  Widget _lines(double titleWidth, {required List<RowWord> below}) {
    final second = _secondLine;
    final states = [..._statesBelow, ...below];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: row.cover != null && row.number == null ? 2.5 : 0.5,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.max(0, titleWidth)),
          child: TrackRowTitle(row, scrolls: isActive || row.isPlaying),
        ),
        if (second.isNotEmpty || states.isNotEmpty)
          TrackRowPart(
            row,
            child: FactsAndState(
              facts: second,
              states: states,
              step: .detail,
              ink: row.isPlaying && !isWide ? .firstInk : .textMuted,
              explanation: _hasStatesBeside && below.isEmpty
                  ? null
                  : row.codecExplanation,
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

  /// What is left of it where its words stand in the second line.
  BesideLines get _barsBeside =>
      BesideLines(const [], hasBars: _hasBars, hasGap: _hasBars);
}
