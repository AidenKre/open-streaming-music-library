import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/player_slider.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// The position in the [track], a slider that moves it, and the length, in one
/// line as wide as its room.
class PlayerSeekLine extends ConsumerWidget {
  const PlayerSeekLine({super.key, required this.track});

  final PlayerTrack track;

  static const _beforeSlider = 12.0;
  static const _afterSlider = 14.0;

  /// With plain text. Larger text takes room from the slider too.
  static const _leastSlider = 61.0;

  /// The room at [context] in which the slider can still be used.
  static double leastWidthAt(BuildContext context, {Duration? length}) =>
      2 * _widthOf(context, length ?? Duration.zero) +
      _beforeSlider +
      _leastSlider / textScaleOf(context) +
      _afterSlider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final length = track.length;
    final position = ref.watch(playerPositionProvider);
    final osml = context.osml;
    // As wide as the length, so that the slider stays where it is.
    final positionWidth = math.max(
      _widthOf(context, position),
      _widthOf(context, length ?? Duration.zero),
    );
    return Row(
      children: [
        SizedBox(
          width: positionWidth,
          child: _time(context, position, ink: osml.color(.text), align: .end),
        ),
        const SizedBox(width: _beforeSlider),
        Expanded(child: PlayerSlider(track: track, isLoading: false)),
        if (length != null) ...[
          const SizedBox(width: _afterSlider),
          _time(
            context,
            length,
            ink: osml.color(.textMuted),
            weight: const FontWeight(320),
          ),
        ],
      ],
    );
  }

  /// A screen reader hears it with the slider.
  Widget _time(
    BuildContext context,
    Duration time, {
    required Color ink,
    FontWeight weight = .w500,
    TextAlign align = .start,
  }) => ExcludeSemantics(
    child: Text(
      formatTrackTime(time),
      maxLines: 1,
      softWrap: false,
      textAlign: align,
      style: context.osml.type(.body).copyWith(color: ink, fontWeight: weight),
    ),
  );
}

/// How wide [time] is typed as a position, in whole pixels as a [Text] is.
double _widthOf(BuildContext context, Duration time) => typedWidth(
  context,
  TextSpan(
    text: formatTrackTime(time),
    style: context.osml.type(.body).copyWith(fontWeight: .w500),
  ),
).ceilToDouble();
