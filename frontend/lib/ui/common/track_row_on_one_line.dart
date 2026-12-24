import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/typed_width.dart';

import 'playing_bars.dart';
import 'row_buttons.dart';
import 'row_lines.dart';
import 'row_words.dart';
import 'track_row.dart';
import 'track_row_parts.dart';
import 'track_row_words.dart';

/// All that [row] says from its title on, in columns on one line.
///
/// The actions lie over the columns, so nothing moves when they come. The title
/// alone makes room for them.
class TrackRowOnOneLine extends StatelessWidget {
  const TrackRowOnOneLine(this.row, {super.key, required this.isActive});

  final TrackRow row;

  /// Whether a pointer or the focus is on the row.
  final bool isActive;

  bool get _hasStates =>
      row.isPlaying || row.offersDownload || row.states().isNotEmpty;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) => Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, whole) => _underActions(whole.maxWidth),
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

  Widget _underActions(double width) => Row(
    children: [
      Expanded(
        child: LayoutBuilder(
          builder: (context, open) => _columns(context, width, open.maxWidth),
        ),
      ),
      if (row.hasActions)
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: LinesBesideActions.actionsShare * width,
          ),
          child: Padding(
            // They stand 2 pixels above the middle of the row.
            padding: const EdgeInsets.only(bottom: 4),
            child: RowActionButtons(
              row.actions,
              isShown: isActive,
              isSmall: true,
            ),
          ),
        ),
    ],
  );

  /// The columns in [width] pixels, of which [open] are not under the actions.
  Widget _columns(BuildContext context, double width, double open) {
    final names = [?row.artist, ?row.album];
    final scale = textScaleOf(context);
    final column = names.isEmpty
        ? math.min(164 * scale, 0.6 * width)
        : math.min(250.0, width / (1 + names.length + (_hasStates ? 1 : 0)));
    final isAlone = names.isEmpty && !_hasStates;
    final gap = row.isPlaying ? 0 : 10;
    final statesLeft = (1 + names.length) * column;

    return SizedBox(
      width: open,
      height: 44,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          _place(
            left: 0,
            width: isAlone ? open : math.min(column - gap, open),
            child: TrackRowTitle(row, scrolls: isActive || row.isPlaying),
          ),
          for (final (index, name) in names.indexed)
            _place(
              left: (1 + index) * column,
              width: column - 10,
              child: TrackRowPart(row, child: RowWords([RowWord(name)])),
            ),
          if (_hasStates)
            _place(
              left: statesLeft,
              width: math.max(0, width - statesLeft),
              child: _States(row),
            ),
        ],
      ),
    );
  }

  Widget _place({
    required double left,
    required double width,
    required Widget child,
  }) => Positioned(
    left: left,
    width: width,
    top: 0,
    bottom: 0,
    child: Align(alignment: Alignment.centerLeft, child: child),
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

  /// [hasDownload] is whether they tell how the download stands.
  List<RowWord> _words({required bool isBrief, bool hasDownload = true}) => [
    if (row.isPlaying)
      const RowWord.state('Playing', ink: .firstInk, isInCapitals: true),
    ...row.states(isBrief: isBrief, hasTick: true, hasDownload: hasDownload),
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
