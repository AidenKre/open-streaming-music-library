import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/slider.dart';
import 'package:frontend/ui/design/typed_width.dart';

/// The position in the [track], a slider that moves it, and the length, in one
/// line as wide as its room.
class PlayerSeekLine extends ConsumerStatefulWidget {
  const PlayerSeekLine({super.key, required this.track});

  final PlayerTrack track;

  static const _beforeSlider = 12.0;
  static const _afterSlider = 14.0;
  static const _leastSlider = 40.0;

  /// The room at [context] in which the slider can still be used.
  static double leastWidthAt(BuildContext context, {Duration? length}) =>
      2 * _widthOf(context, length ?? Duration.zero) +
      _beforeSlider +
      _leastSlider +
      _afterSlider;

  @override
  ConsumerState<PlayerSeekLine> createState() => _PlayerSeekLineState();
}

const _step = Duration(seconds: 5);

String _words(Duration time) => formatTrackDuration(time.inSeconds.toDouble());

/// How wide [time] is typed as a position, in whole pixels as a [Text] is.
double _widthOf(BuildContext context, Duration time) => typedWidth(
  context,
  TextSpan(
    text: _words(time),
    style: context.osml.type(.body).copyWith(fontWeight: .w500),
  ),
).ceilToDouble();

class _PlayerSeekLineState extends ConsumerState<PlayerSeekLine> {
  bool _isDragged = false;

  /// Kept for [dispose], which cannot read a provider.
  late PlayerCommands _commands;

  Duration? get _seekableLength =>
      widget.track.canSeek ? widget.track.length : null;

  @override
  void dispose() {
    if (_isDragged) {
      // No provider may change while the tree is built.
      WidgetsBinding.instance.addPostFrameCallback((_) => _seekNowhere());
    }
    super.dispose();
  }

  /// The place at [value], from 0 to 1, of a track of [length].
  Duration _placeAt(double value, Duration length) =>
      Duration(milliseconds: (length.inMilliseconds * value).round());

  void _dragTo(double value) {
    if (!_isDragged) {
      _isDragged = true;
      _commands.startSeek();
    }
    if (_seekableLength case final length?) {
      _commands.dragSeek(_placeAt(value, length));
    }
  }

  void _release(double value) {
    _dragTo(value);
    _isDragged = false;
    _commands.releaseSeek();
  }

  void _giveUp(double _) {
    _isDragged = false;
    _seekNowhere();
  }

  /// A seek that is let go before it was moved goes nowhere.
  void _seekNowhere() => _commands
    ..startSeek()
    ..releaseSeek();

  @override
  Widget build(BuildContext context) {
    _commands = ref.watch(playerCommandsProvider);
    final length = widget.track.length;
    final position = positionWithin(ref.watch(playerPositionProvider), length);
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
          child: _time(position, ink: osml.color(.text), align: .end),
        ),
        const SizedBox(width: PlayerSeekLine._beforeSlider),
        Expanded(child: _buildSlider(position)),
        if (length != null) ...[
          const SizedBox(width: PlayerSeekLine._afterSlider),
          _time(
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
    Duration time, {
    required Color ink,
    FontWeight weight = .w500,
    TextAlign align = .start,
  }) => ExcludeSemantics(
    child: Text(
      _words(time),
      maxLines: 1,
      softWrap: false,
      textAlign: align,
      style: context.osml.type(.body).copyWith(color: ink, fontWeight: weight),
    ),
  );

  Widget _buildSlider(Duration position) {
    final length = _seekableLength;
    return Slider(
      label: 'Position',
      value: partOfTrack(position, length),
      valueInWords: (value) => length == null
          ? ''
          : '${_words(_placeAt(value, length))} of ${_words(length)}',
      step: partOfTrack(_step, length) ?? 0,
      onChanging: _dragTo,
      onChanged: _release,
      onCancelled: _giveUp,
    );
  }
}
