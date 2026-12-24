/// A thumbnail the server makes of a cover, from the smallest to the largest.
enum CoverSize {
  small(128),
  large(512);

  const CoverSize(this.pixels);
  final int pixels;

  /// How much [large] may be enlarged before the original looks better.
  static const _mostEnlarged = 1.25;

  /// The smallest thumbnail that need not be enlarged for a cover whose
  /// longer side is drawn [physicalPixels] long, or [large] where it is
  /// enlarged by no more than can hardly be seen; null, the original, for a
  /// longer side. An unknown (null) length gets [large].
  static CoverSize? forWidth(int? physicalPixels) => switch (physicalPixels) {
    null => large,
    final side when side <= small.pixels => small,
    final side when side <= large.pixels * _mostEnlarged => large,
    _ => null,
  };
}
