import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/pressed_ground.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'playing_bars.dart';
import 'row_words.dart';
import 'track_row.dart';
import 'track_row_words.dart';

/// A part of [row] that only shows something. The row speaks for it, and it
/// fades with the row.
class TrackRowPart extends StatelessWidget {
  const TrackRowPart(this.row, {super.key, required this.child});

  final TrackRow row;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Opacity(
      opacity: row.canPlay && row.tickBox != .unpickable ? 1 : 0.5,
      child: child,
    ),
  );
}

/// The title of [row]. While it does not scroll, one too long is cut.
class TrackRowTitle extends StatelessWidget {
  const TrackRowTitle(this.row, {super.key, required this.scrolls});

  final TrackRow row;
  final bool scrolls;

  FontWeight get _weight {
    if (row.isPlaying || row.tickBox == .ticked) return const FontWeight(650);
    if (row.isNext) return FontWeight.w600;
    if (row.cover == null) return FontWeight.w400;
    return FontWeight(row.number == null ? 520 : 420);
  }

  @override
  Widget build(BuildContext context) => TrackRowPart(
    row,
    child: OsmlMotion(
      allowed: scrolls && OsmlMotion.allowedOf(context),
      child: Marquee(
        lines: [
          MarqueeLine(
            row.title,
            style: TextStyle(
              color: context.osml.color(.text),
              fontWeight: _weight,
            ),
          ),
        ],
      ),
    ),
  );
}

/// The number of [row], at least [width] pixels wide.
class TrackRowNumber extends StatelessWidget {
  const TrackRowNumber(this.row, {super.key, required this.width});

  final TrackRow row;
  final double width;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final standsOut = row.isPlaying || row.isNext;
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: width),
      child: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Text(
          row.cover == null ? '${row.number}'.padLeft(2, '0') : '${row.number}',
          style: osml
              .type(.body)
              .copyWith(
                color: osml.color(standsOut ? .firstInk : .textMuted),
                fontWeight: standsOut ? FontWeight.w600 : null,
              ),
        ),
      ),
    );
  }
}

/// What stands before the title of [row]: the tick box, the number, the cover.
/// In a compact row without a cover the number stands in the line of the title
/// instead.
class TrackRowLead extends StatelessWidget {
  const TrackRowLead(this.row, {super.key, required this.isWide});

  final TrackRow row;
  final bool isWide;

  static const _tickWidth = 40.0;

  /// The room for the bars before a number.
  static const _barsWidth = 26.0;
  static const _coverGap = 12.0;

  bool get _hasNumber => row.number != null && (isWide || row.cover != null);

  bool get _hasBars => _hasNumber && row.cover == null && row.tickBox == null;

  double get _coverSize => row.number == null ? 40 : 36;

  /// The number takes the room up to the title. That begins at the same place
  /// with a tick box, which grows more with the text than the bars it replaces.
  double _numberWidthAt(BuildContext context) {
    if (row.cover != null) return 22;
    const besideBars = 48.0;
    if (row.tickBox == null) return besideBars;
    return besideBars - (_tickWidth - _barsWidth) * _scaleOf(context);
  }

  static double _scaleOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(1);

  /// How wide it is at [context].
  double widthAt(BuildContext context) =>
      (row.tickBox == null ? 0 : _tickWidth * _scaleOf(context)) +
      (_hasBars ? _barsWidth * _scaleOf(context) : 0) +
      (_hasNumber ? _numberWidthAt(context) : 0) +
      (row.cover == null ? 0 : _coverSize + _coverGap);

  @override
  Widget build(BuildContext context) => TrackRowPart(
    row,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (row.tickBox case final look?)
          SizedBox(
            width: _tickWidth * _scaleOf(context),
            child: Align(
              alignment: Alignment.centerLeft,
              heightFactor: 1,
              child: Sign(
                look.sign,
                label: row.title,
                weight: look.weight,
                ink: look.ink,
              ),
            ),
          ),
        if (_hasBars)
          SizedBox(
            width: _barsWidth * _scaleOf(context),
            child: row.isPlaying
                ? const Align(
                    alignment: Alignment.centerLeft,
                    heightFactor: 1,
                    child: PlayingBars(),
                  )
                : null,
          ),
        if (_hasNumber) TrackRowNumber(row, width: _numberWidthAt(context)),
        if (row.cover case final cover?)
          Padding(
            padding: const EdgeInsets.only(right: _coverGap),
            child: SizedBox.square(dimension: _coverSize, child: cover),
          ),
      ],
    ),
  );
}

/// Download, or 'Download again', typed among the words of [row]. Only for a
/// row that offers it.
class TrackRowDownload extends StatelessWidget {
  const TrackRowDownload(this.row, {super.key, this.hasSign = true});

  final TrackRow row;

  /// Whether its sign is typed before the words.
  final bool hasSign;

  /// How wide that of [row] is at [context], with its sign.
  static double widthAt(BuildContext context, TrackRow row) =>
      typedWidth(context, TrackRowDownload(row)._spanIn(context.osml));

  TextSpan _spanIn(OsmlTokens osml) => TextSpan(
    text: [
      if (hasSign) OsmlSign.download.characters,
      row.downloadLabel,
    ].join(' '),
    style: osml
        .type(.body)
        .copyWith(
          fontWeight: const FontWeight(520),
          color: osml.color(.firstInk),
        ),
  );

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: () => row.onDownload!(row.id),
    ringOutside: 4,
    builder: (_, states) => Semantics(
      button: true,
      label: row.downloadLabel,
      excludeSemantics: true,
      child: PressedGround(
        isPressed: states.contains(WidgetState.pressed),
        child: Text.rich(
          _spanIn(context.osml),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ),
  );
}
