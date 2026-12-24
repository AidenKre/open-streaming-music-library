/// A thumbnail the server makes of a cover.
enum CoverSize {
  small(128),
  large(512);

  const CoverSize(this.pixels);
  final int pixels;

  /// The smallest thumbnail that need not be enlarged for a cover drawn
  /// [physicalPixels] wide; null, the original, when none is wide enough. An
  /// unknown (null) width gets [large].
  static CoverSize? forWidth(int? physicalPixels) => switch (physicalPixels) {
    null => large,
    final width when width <= small.pixels => small,
    final width when width <= large.pixels => large,
    _ => null,
  };
}
