/// A thumbnail the server makes of a cover, from the smallest to the largest.
enum CoverSize {
  small(128),
  large(512);

  const CoverSize(this.pixels);
  final int pixels;

  /// The smallest thumbnail that need not be enlarged for a cover whose
  /// longer side is drawn [physicalPixels] long; null, the original, when none
  /// is large enough. An unknown (null) length gets [large].
  static CoverSize? forWidth(int? physicalPixels) => physicalPixels == null
      ? large
      : values.where((size) => physicalPixels <= size.pixels).firstOrNull;
}
