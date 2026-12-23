import 'dart:ui' show ClipOp;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/typed_frame.dart';

import 'cover_picture.dart';

/// What a [Cover] is cut to: [square] for a track and an album, [round] for an
/// artist.
enum CoverShape { square, round }

/// The cover of a track or an album, or the picture of an artist. It fills the
/// box it is given; what of the picture does not fit in there is cut off.
///
/// While the picture loads, a shimmer in the same shape stands in its place, on
/// the clock of the page. Without a picture, and after a load that failed, a
/// [CoverPlaceholder] does, whatever the [shape]. A load that failed is tried
/// again when the connection returns.
///
/// A screen reader skips it.
class Cover extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final picture = CoverPicture(
      coverArtId,
      loading: CoverShimmer(seed: seed),
      missing: CoverPlaceholder(seed: seed),
    );
    return ExcludeSemantics(
      child: switch (shape) {
        .square => picture,
        .round => _RoundCut(child: picture),
      },
    );
  }
}

/// The place of a picture there is none of: a typed frame along the edges of
/// the box it is given, crossed from corner to corner. From a width of 100
/// pixels on it has the words 'No cover' in its middle.
///
/// A screen reader skips it.
class CoverPlaceholder extends StatelessWidget {
  const CoverPlaceholder({super.key, this.seed = 0});

  /// Picks the marks of the frame and the cross.
  final int seed;

  @override
  Widget build(BuildContext context) {
    final ink = context.osml.color(.borderStrong);
    return ExcludeSemantics(
      child: OsmlTextScaleCap(
        child: LayoutBuilder(
          builder: (context, room) {
            final hasWords = room.maxWidth >= 100;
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

/// Cuts [child] to the circle in its box, but leaves a [CoverPlaceholder] in it
/// whole.
class _RoundCut extends SingleChildRenderObjectWidget {
  const _RoundCut({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRoundCut();
}

class _RenderRoundCut extends RenderClipOval {
  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_holdsPlaceholder(this)) return super.paint(context, offset);
    layer = null;
    context.paintChild(child!, offset);
  }

  static bool _holdsPlaceholder(RenderObject object) {
    if (object case RenderCustomPaint(painter: _PlaceholderPainter())) {
      return true;
    }
    var isBelow = false;
    object.visitChildren(
      (child) => isBelow = isBelow || _holdsPlaceholder(child),
    );
    return isBelow;
  }
}
