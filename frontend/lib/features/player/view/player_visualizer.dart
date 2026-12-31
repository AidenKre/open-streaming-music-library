import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/player/view/in_view.dart';
import 'package:frontend/features/player/view/visualizer_landscape.dart';
import 'package:frontend/features/player/view/visualizer_line.dart';
import 'package:frontend/features/player/view/visualizer_painter.dart';
import 'package:frontend/features/player/view/visualizer_typing.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/ui/common/crop_marks.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The picture of the sound that plays, as mountain lines: nothing where the
/// visualizer may not run.
///
/// It moves while the track is heard. Out of sight it asks for no levels,
/// unless the track is paused: then it keeps the picture it stood still with.
class PlayerVisualizer extends ConsumerWidget {
  const PlayerVisualizer({super.key, required this.isWide});

  final bool isWide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = ref.watch(
      playerStateProvider.select((player) => player.visualizerRuns),
    );
    if (!runs) return const SizedBox.shrink();
    return InView(
      builder: (_, isInView) => _Picture(
        shape: isWide ? _Shape.wide : _Shape.compact,
        isInView: isInView,
      ),
    );
  }
}

/// The room of the picture, and where the landscape stands in it.
enum _Shape {
  compact(
    LandscapeSize.compact,
    room: 64,
    top: 3,
    side: 4,
    height: 62,
    hasPitches: false,
  ),
  wide(
    LandscapeSize.wide,
    room: 162,
    top: 23,
    side: 6,
    height: 116,
    hasPitches: true,
  );

  const _Shape(
    this.landscape, {
    required this.room,
    required this.top,
    required this.side,
    required this.height,
    required this.hasPitches,
  });

  final LandscapeSize landscape;
  final double room;
  final double top;
  final double side;
  final double height;

  /// Whether pitches are named under the landscape.
  final bool hasPitches;
}

class _Picture extends ConsumerStatefulWidget {
  const _Picture({required this.shape, required this.isInView});

  final _Shape shape;
  final bool isInView;

  @override
  ConsumerState<_Picture> createState() => _PictureState();
}

class _PictureState extends ConsumerState<_Picture> {
  final _characters = InkCharacters();

  @override
  void dispose() {
    _characters.dispose();
    super.dispose();
  }

  List<String> _watchWords() {
    final (title, artist) = ref.watch(
      playerStateProvider.select(
        (player) => (player.track?.title, player.track?.artist),
      ),
    );
    return landscapeWords(title, artist);
  }

  @override
  Widget build(BuildContext context) {
    final _Picture(:shape, :isInView) = widget;
    final isPlaying = ref.watch(visualizerPlayingProvider);
    final levels = isInView || !isPlaying
        ? ref.watch(visualizerLevelsProvider)
        : const LevelBuffer.empty();
    final words = _watchWords();
    // Without levels there is nothing to move, and no position to ask for.
    final isKnown = levels != const LevelBuffer.empty();
    final commands = isKnown ? ref.watch(visualizerCommandsProvider) : null;
    return ExcludeSemantics(
      child: SizedBox(
        height: shape.room,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: shape.side,
              right: shape.side,
              top: shape.top,
              height: shape.height,
              child: MotionClock(
                runs: isPlaying && isInView && isKnown,
                builder: (context, time) => RepaintBoundary(
                  child: CustomPaint(
                    painter: LandscapePainter(
                      levels: levels,
                      positionNow: () =>
                          commands?.positionNow() ?? Duration.zero,
                      size: shape.landscape,
                      tokens: context.osml,
                      characters: _characters,
                      words: words,
                      time: time,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: shape.side,
              right: shape.side,
              // The frame stands a little below the landscape.
              top: shape.top + 4,
              height: shape.height,
              child: const CropMarks(outside: 7, child: SizedBox.expand()),
            ),
            Positioned(
              left: shape.side,
              right: shape.side,
              top: shape.top + shape.height,
              child: _Foot(hasPitches: shape.hasPitches),
            ),
          ],
        ),
      ),
    );
  }
}

/// The typed line under the landscape, and on a wide page the pitches.
class _Foot extends StatelessWidget {
  const _Foot({required this.hasPitches});

  final bool hasPitches;

  static const _height = 24.0;
  static const _line = 5.0;
  static const _names = 9.0;

  /// Where a name begins beside its mark; the last one ends near it.
  static const _beside = 2.0;
  static const _before = 26.0;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final style = osml
        .type(.label)
        .copyWith(
          color: osml.color(.textMuted),
          fontWeight: FontWeight.w400,
          fontSize: osml.typeSize(.pitch),
        );
    return SizedBox(
      height: _height,
      child: LayoutBuilder(
        builder: (context, room) {
          final places = [
            if (hasPitches)
              for (final pitch in landscapePitches)
                (
                  x: room.maxWidth * landscapeAlongLine(pitch.place),
                  isLast: pitch == landscapePitches.last,
                  name: pitch.name,
                ),
          ];
          return CustomPaint(
            painter: _FootPainter(
              line: osml.color(.border),
              mark: osml.color(.textMuted),
              places: [for (final place in places) place.x],
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final place in places)
                  Positioned(
                    left: place.x - (place.isLast ? _before : _beside),
                    top: _names,
                    child: Text(place.name, style: style),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _FootPainter extends CustomPainter {
  const _FootPainter({
    required this.line,
    required this.mark,
    required this.places,
  });

  final Color line;
  final Color mark;
  final List<double> places;

  @override
  void paint(Canvas canvas, Size size) {
    const y = _Foot._line;
    InkMarks.kept(canvas, weight: FontWeight.w500).strikeLine(
      const MarkLine('-', gap: 6, size: 10),
      const Offset(0, y),
      Offset(size.width, y),
      ink: line,
      seed: 1,
    );
    final marks = InkMarks.kept(canvas, weight: FontWeight.w600);
    for (final x in places) {
      marks.strike('|', Offset(x, y), 10, mark);
    }
  }

  @override
  bool shouldRepaint(_FootPainter old) =>
      line != old.line || mark != old.mark || !listEquals(places, old.places);
}
