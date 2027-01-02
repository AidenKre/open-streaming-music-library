import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'playing_bars.dart';
import 'row_buttons.dart';
import 'row_words.dart';
import 'track_row.dart';
import 'track_row_cells.dart';
import 'track_row_parts.dart';
import 'track_row_words.dart';

/// All that [row] says from its title on, in columns on one line.
///
/// The actions lie over the columns, so nothing moves when they come. Download
/// they never cover: see [TrackRowCells].
class TrackRowOnOneLine extends StatelessWidget {
  const TrackRowOnOneLine(this.row, {super.key, required this.isActive});

  final TrackRow row;

  /// Whether a pointer or the focus is on the row.
  final bool isActive;

  List<TrackColumn> get _columns => [
    for (final column in TrackColumn.values)
      if (row.columns.contains(column)) column,
  ];

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, whole) => _cells(context, whole.maxWidth),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 0.5 * room.maxWidth),
          child: TrackRowPart(
            row,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: RowWords([
                if (row.detail case final detail?) RowWord(detail),
                if (row.lengthText case final length?)
                  RowWord(length, ink: row.isPlaying ? .text : null),
              ]),
            ),
          ),
        ),
      ],
    ),
  );

  /// The columns in [width] pixels, and the actions over them.
  Widget _cells(BuildContext context, double width) {
    final columns = _columns;
    final hasNames = columns.any((column) => column != .state);
    return CustomMultiChildLayout(
      delegate: TrackRowCells(
        columnWidth: hasNames
            ? math.min(
                row.cover == null ? 250 : 326,
                width / (1 + columns.length),
              )
            : math.min(164 * textScaleOf(context), 0.6 * width),
        columns: columns,
        titleGap: row.isPlaying ? 0 : 10,
        holdsState: columns.contains(TrackColumn.state) && row.offersDownload,
      ),
      children: [
        _cell(.title, TrackRowTitle(row, scrolls: isActive || row.isPlaying)),
        for (final column in columns)
          _cell(.of(column), switch (column) {
            .artist => _name(row.artist),
            .album => _name(row.album),
            .state => _States(row),
          }),
        if (row.hasActions)
          LayoutId(
            id: TrackRowCell.actions,
            child: RowActionButtons(
              row.actions,
              isShown: isActive,
              isSmall: true,
              gapBefore: 0,
            ),
          ),
      ],
    );
  }

  Widget _name(String? name) => name == null
      ? const SizedBox.shrink()
      : TrackRowPart(row, child: RowWords([RowWord(name)]));

  /// Shows nothing of [child] where it is given no width.
  Widget _cell(TrackRowCell cell, Widget child) => LayoutId(
    id: cell,
    child: LayoutBuilder(
      builder: (_, room) => room.maxWidth > 0 ? child : const SizedBox.shrink(),
    ),
  );
}

/// How the track stands, and Download. Where there is no room for both,
/// 'Download again' also tells that the download is damaged; where that is
/// still too much, Download is left out.
class _States extends StatelessWidget {
  const _States(this.row);

  final TrackRow row;

  static const _gap = 18.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => _fitted(context, room.maxWidth),
  );

  Widget _fitted(BuildContext context, double room) {
    final osml = context.osml;
    double wordsWidth(List<RowWord> words) =>
        typedWidth(context, RowWords.spanOf(osml, words));

    final whole = _words(isBrief: false);
    final before = row.isPlaying ? _besidePlaying(context) : 0.0;
    final words = before + wordsWidth(whole) <= room
        ? whole
        : _words(isBrief: true);
    if (!row.offersDownload) return _row(words);

    final downloadWidth = TrackRowDownload(row).widthAt(context);
    if (words.isEmpty) {
      return _row(
        words,
        download: TrackRowDownload(row, hasSign: downloadWidth <= room),
      );
    }
    if (before + wordsWidth(words) + _gap + downloadWidth <= room) {
      return _row(words, download: TrackRowDownload(row));
    }
    if (row.download is DownloadDamaged) {
      final others = _words(isBrief: true, hasDownload: false);
      final again = TrackRowDownload(row, hasSign: false);
      if (others.isEmpty ||
          before + wordsWidth(others) + _gap + again.widthAt(context) <= room) {
        return _row(others, download: again);
      }
    }
    return _row(words);
  }

  /// While the user picks tracks, '[√]' stands for a picked one only.
  bool get _hidesSaved => row.tickBox != null && row.download is DownloadSaved;

  /// [hasDownload] is whether they tell how the download stands.
  List<RowWord> _words({required bool isBrief, bool hasDownload = true}) => [
    if (row.isPlaying)
      const RowWord.state('Playing', ink: .firstInk, isInCapitals: true),
    ...row.states(
      isBrief: isBrief,
      hasTick: true,
      hasDownload: hasDownload && !_hidesSaved,
    ),
  ];

  /// The bars stand before the number where there is one.
  bool get _hasBars => row.isPlaying && row.number == null;

  /// Before the words of a track that is playing.
  double get _playingGap => _hasBars ? 7 : 10;

  double _besidePlaying(BuildContext context) =>
      _playingGap + (_hasBars ? PlayingBars.widthAt(context) : 0);

  /// Beside [words] the [download] takes its whole width, so there has to be
  /// room for both.
  Widget _row(List<RowWord> words, {Widget? download}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (_hasBars) TrackRowPart(row, child: const PlayingBars()),
      if (row.isPlaying) SizedBox(width: _playingGap),
      if (words.isNotEmpty)
        Flexible(
          child: TrackRowPart(
            row,
            child: RowWords(words, explanation: row.codecExplanation),
          ),
        ),
      if (download != null)
        if (words.isEmpty)
          Flexible(child: download)
        else ...[
          const SizedBox(width: _gap),
          download,
        ],
    ],
  );
}
