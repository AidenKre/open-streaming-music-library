import 'dart:ui' show ClipOp;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/cover_print.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/typed_frame.dart';

import 'cover_picture.dart';
import 'printed_cover.dart';

/// How covers are drawn, null until this device's settings are read.
final coverStyleProvider = Provider<CoverStyle?>((ref) {
  final settings = ref.watch(settingsProvider);
  return settings.hasValue || settings.hasError
      ? settings.get(Setting.coverStyle)
      : null;
});

/// What a [Cover] is cut to: [square] for a track and an album, [round] for an
/// artist.
enum CoverShape { square, round }

/// The cover of a track or an album, or the picture of an artist. It fills the
/// box it is given; what of the picture does not fit in there is cut off.
///
/// It is drawn in the style that [coverStyleProvider] names, and looks the same
/// in every theme. While it loads, a shimmer in the same shape stands in its
/// place, in one wave with the others of its [ShimmerGroup]. Without a picture,
/// and after a load that failed, a [CoverPlaceholder] does, whatever the
/// [shape]. A load that failed is tried again when the connection returns. On
/// [CoverPlates] both lie on the colour of the page, which hides the plates.
///
/// A screen reader skips it.
class Cover extends ConsumerWidget {
  const Cover(
    this.coverArtId, {
    super.key,
    this.shape = CoverShape.square,
    this.seed = 0,
  });

  /// Null for something without a cover.
  final int? coverArtId;

  final CoverShape shape;

  /// The number of the row or tile, so that neighbours that load or have no
  /// picture are not typed alike.
  final int seed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shimmer = CoverShimmer(seed: seed);
    final ground = CoverPlates.areUnder(context)
        ? context.osml.color(.background)
        : null;
    Widget onGround(Widget standIn) =>
        ground == null ? standIn : ColoredBox(color: ground, child: standIn);

    final loading = switch (shape) {
      .square => onGround(shimmer),
      .round => ClipOval(child: shimmer),
    };
    final missing = onGround(CoverPlaceholder(seed: seed));

    Widget picture([CoverPrint? print]) => CoverPicture(
      coverArtId,
      print: print,
      loading: loading,
      frame: switch (shape) {
        .square => null,
        .round => (picture) => ClipOval(child: picture),
      },
      missing: missing,
    );

    return ExcludeSemantics(
      child: switch (ref.watch(coverStyleProvider)) {
        null => coverArtId == null ? missing : loading,
        final style => picture(coverPrintFor(style)),
      },
    );
  }
}

/// How a cover in [style] is printed; null for the picture itself.
CoverPrint? coverPrintFor(CoverStyle style) => switch (style) {
  .asciiFullColor || .asciiMutedColor => _inFullColour,
  .asciiThemeInks => _inThemeInks,
  .plain => null,
};

const CoverPrint _inFullColour = (
  style: .asciiFullColor,
  drawing: printInFullColour,
);

const CoverPrint _inThemeInks = (
  style: .asciiThemeInks,
  drawing: printInTwoInks,
);

/// The place of a picture there is none of: a typed frame along the edges of
/// the box it is given, crossed from corner to corner. From a width of 100
/// pixels on it has the words 'No cover' in its middle, where it [saysSo].
///
/// A screen reader skips it.
class CoverPlaceholder extends StatelessWidget {
  const CoverPlaceholder({super.key, this.seed = 0, this.saysSo = true});

  /// Picks the marks of the frame and the cross.
  final int seed;

  /// Whether it has its words. Not where words beside it say what is missing.
  final bool saysSo;

  @override
  Widget build(BuildContext context) {
    final ink = context.osml.color(.borderStrong);
    return ExcludeSemantics(
      child: OsmlTextScaleCap(
        child: LayoutBuilder(
          builder: (context, room) {
            final hasWords = saysSo && room.maxWidth >= 100;
            return CustomPaint(
              size: Size.infinite,
              painter: _PlaceholderPainter(
                ink: ink.withValues(alpha: ink.a * 0.7),
                seed: seed,
                bareMiddle: hasWords
                    ? const Size(94, 28) * textScaleOf(context)
                    : Size.zero,
              ),
              child: hasWords ? const Center(child: _Words()) : null,
            );
          },
        ),
      ),
    );
  }
}

class _Words extends StatelessWidget {
  const _Words();

  @override
  Widget build(BuildContext context) => Text(
    'No cover',
    maxLines: 1,
    softWrap: false,
    style: context.osml
        .type(.body)
        .copyWith(color: context.osml.color(.textMuted)),
  );
}

/// Types the frame and the cross of a [CoverPlaceholder].
class _PlaceholderPainter extends CustomPainter {
  const _PlaceholderPainter({
    required this.ink,
    required this.seed,
    required this.bareMiddle,
  });

  final Color ink;
  final int seed;

  /// The room in the middle that the cross leaves to the words.
  final Size bareMiddle;

  @override
  void paint(Canvas canvas, Size size) {
    final place = Offset.zero & size;
    paintFrame(canvas, place, marks: .sparse, ink: ink, seed: seed);

    final cross = place.deflate(9);
    canvas
      ..save()
      ..clipRect(
        Alignment.center.inscribe(bareMiddle, place),
        clipOp: ClipOp.difference,
      );
    final marks = InkMarks.kept(canvas, weight: FontWeight.w400);
    for (final (index, (character, from, to)) in [
      (r'\', cross.topLeft, cross.bottomRight),
      ('/', cross.bottomLeft, cross.topRight),
    ].indexed) {
      marks.strikeLine(
        MarkLine(character, gap: 10, size: 11, missing: 0.08),
        from,
        to,
        ink: ink,
        seed: seed + index,
      );
    }
    marks.dispose();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PlaceholderPainter old) =>
      ink != old.ink || seed != old.seed || bareMiddle != old.bareMiddle;
}
