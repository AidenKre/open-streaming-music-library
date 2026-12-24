/// A thumbnail the server makes of a cover, from the smallest to the largest.
enum CoverSize {
  small(128),
  large(512);

  const CoverSize(this.pixels);
  final int pixels;

  /// The smallest thumbnail that need not be enlarged for a cover drawn
  /// [physicalPixels] wide; null, the original, when none is wide enough. An
  /// unknown (null) width gets [large].
  static CoverSize? forWidth(int? physicalPixels) => physicalPixels == null
      ? large
      : values.where((size) => physicalPixels <= size.pixels).firstOrNull;
}
