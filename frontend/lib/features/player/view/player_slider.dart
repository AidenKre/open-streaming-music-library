import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/ui/design/line_look.dart';
import 'package:frontend/ui/design/slider.dart';

const _step = Duration(seconds: 5);

/// Shows the position in [track] and moves it. Off while there is no track,
/// while its length is not known and while [isLoading].
class PlayerSlider extends ConsumerStatefulWidget {
  const PlayerSlider({
    super.key,
    required this.track,
    required this.isLoading,
    this.look = .thin,
  });

  final PlayerTrack? track;
  final bool isLoading;
  final LineLook look;

  @override
  ConsumerState<PlayerSlider> createState() => _PlayerSliderState();
}

class _PlayerSliderState extends ConsumerState<PlayerSlider> {
  bool _isDragged = false;

  /// Kept for [dispose], which cannot read a provider.
  late PlayerCommands _commands;

  Duration? get _seekableLength => switch (widget.track) {
    final track? when track.canSeek && !widget.isLoading => track.length,
    _ => null,
  };

  @override
  void dispose() {
    if (_isDragged) {
      // No provider may change while the tree is built.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _commands.cancelSeek(),
      );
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
    _commands.cancelSeek();
  }

  @override
  Widget build(BuildContext context) {
    _commands = ref.watch(playerCommandsProvider);
    final length = _seekableLength;
    return Slider(
      label: 'Position',
      value: partOfTrack(ref.watch(playerPositionProvider), length),
      valueInWords: (value) => length == null
          ? ''
          : '${formatTrackTime(_placeAt(value, length))} of '
                '${formatTrackTime(length)}',
      step: partOfTrack(_step, length) ?? 0,
      look: widget.look,
      onChanging: _dragTo,
      onChanged: _release,
      onCancelled: _giveUp,
    );
  }
}
