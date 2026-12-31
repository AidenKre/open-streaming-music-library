import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/painted_apart.dart';
import 'package:frontend/features/player/view/player_slider.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pulled_up.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// The position and the length of [track] over the slider that moves the
/// position. A length that is not known reads '--:--'.
class PlayerTimesAndSlider extends StatelessWidget {
  const PlayerTimesAndSlider({
    super.key,
    required this.track,
    required this.isLoading,
    this.isWide = false,
  });

  /// Null while nothing plays.
  final PlayerTrack? track;
  final bool isLoading;

  /// Whether it is on a wide page, where the slider stands a little lower and
  /// begins a little before the position.
  final bool isWide;

  static const _timesHeight = 18.0;

  /// The slider has empty room of its own above its line.
  static const _overlap = 12.0;
  static const _wideOverlap = 8.0;

  @override
  Widget build(BuildContext context) {
    final track = this.track;
    final length = track != null && track.canSeek ? track.length : null;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        // The slider tells a screen reader both.
        ExcludeSemantics(
          child: Padding(
            padding: EdgeInsets.only(
              left: isWide ? context.osml.space(.xxs) : 0,
            ),
            child: SizedBox(
              height: _timesHeight * textScaleOf(context),
              child: Row(
                children: [
                  const Expanded(
                    child: PaintedApart(
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: _Position(),
                      ),
                    ),
                  ),
                  _Time(
                    length == null ? '--:--' : formatTrackTime(length),
                    ink: context.osml.color(.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
        PulledUp(
          by: isWide ? _wideOverlap : _overlap,
          child: PlayerSlider(track: track, isLoading: isLoading, look: .typed),
        ),
      ],
    );
  }
}

class _Position extends ConsumerWidget {
  const _Position();

  @override
  Widget build(BuildContext context, WidgetRef ref) => _Time(
    formatTrackTime(ref.watch(playerPositionProvider)),
    ink: context.osml.color(.text),
    weight: .w600,
  );
}

class _Time extends StatelessWidget {
  const _Time(this.time, {required this.ink, this.weight});

  final String time;
  final Color ink;
  final FontWeight? weight;

  @override
  Widget build(BuildContext context) => Text(
    time,
    maxLines: 1,
    softWrap: false,
    style: context.osml.type(.body).copyWith(color: ink, fontWeight: weight),
  );
}
