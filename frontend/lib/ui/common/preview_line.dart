import 'package:flutter/widgets.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/slider.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

/// The player line of one previewed file: Play or Pause, a slider over the
/// whole of it, and the place in it, '1:31 / 3:47'. Below stands why it cannot
/// play, where it cannot.
///
/// A drag moves the slider and the time, and seeks when it is let go.
class PreviewLine extends StatefulWidget {
  const PreviewLine({
    super.key,
    required this.name,
    required this.preview,
    required this.length,
    required this.canPlay,
    required this.onPress,
    required this.onSeek,
  });

  /// What is played, for a screen reader.
  final String name;

  /// Without a source unless it is this file that is previewed.
  final PreviewState preview;

  /// The length of the file, for while the preview does not tell it. Null when
  /// it is not known.
  final Duration? length;

  /// Whether a press can play or pause it.
  final bool canPlay;

  final VoidCallback onPress;
  final ValueChanged<Duration> onSeek;

  @override
  State<PreviewLine> createState() => _PreviewLineState();
}

class _PreviewLineState extends State<PreviewLine> {
  static const _step = Duration(seconds: 5);

  /// The room that a time such as '1:31 / 3:47' has, with what separates it
  /// from the slider.
  static const _leastTimeWidth = 120.0;

  /// The place under the finger while the slider is dragged.
  Duration? _dragged;

  Duration? get _whole => widget.preview.duration ?? widget.length;

  bool get _canSeek =>
      widget.preview.position != null && isSeekableLength(_whole);

  @override
  void didUpdateWidget(PreviewLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A slider that goes off ends its drag without a report.
    if (!_canSeek) _dragged = null;
  }

  Duration _placeAt(double value) =>
      Duration(microseconds: (_whole!.inMicroseconds * value).round());

  void _release(double value) {
    final place = _placeAt(value);
    setState(() => _dragged = null);
    widget.onSeek(place);
  }

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return OsmlTextScaleCap(
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          Row(
            children: [
              _button(),
              SizedBox(width: osml.space(.md)),
              Expanded(child: _slider()),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: _leastTimeWidth),
                child: Align(
                  alignment: .centerRight,
                  widthFactor: 1,
                  child: _time(osml),
                ),
              ),
            ],
          ),
          if (widget.preview.message case final message?)
            Text(
              message,
              style: osml.type(.detail).copyWith(color: osml.color(.warning)),
            ),
        ],
      ),
    );
  }

  Widget _button() {
    final isActive = previewIsActive(widget.preview.status);
    return RoundButton(
      size: .large,
      sign: isActive ? .pause : .play,
      label: '${isActive ? 'Pause' : 'Play'} ${widget.name}',
      enabled: widget.canPlay,
      onTap: widget.onPress,
    );
  }

  Widget _slider() {
    final whole = _whole;
    final position = widget.preview.position ?? Duration.zero;
    return Slider(
      label: 'Position in ${widget.name}',
      value: partOfTrack(position, whole),
      valueInWords: (value) => whole == null
          ? ''
          : '${formatTrackTime(_placeAt(value))} of ${formatTrackTime(whole)}',
      step: partOfTrack(_step, whole) ?? 0,
      enabled: _canSeek,
      onChanging: (value) => setState(() => _dragged = _placeAt(value)),
      onChanged: _release,
      onCancelled: (_) => setState(() => _dragged = null),
    );
  }

  /// A screen reader hears it with the slider. At rest it starts at 0:00,
  /// which says nothing without a length.
  Widget _time(OsmlTokens osml) {
    final isActive = previewIsActive(widget.preview.status);
    final position = _dragged ?? widget.preview.position;
    final text = switch (_whole) {
      final whole? =>
        '${formatTrackTime(position ?? Duration.zero)} / '
            '${formatTrackTime(whole)}',
      null => position == null ? '' : formatTrackTime(position),
    };
    return ExcludeSemantics(
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        style: osml
            .type(.body)
            .copyWith(
              color: osml.color(isActive ? .text : .textMuted),
              fontWeight: isActive ? OsmlWeight.label : OsmlWeight.quiet,
            ),
      ),
    );
  }
}
