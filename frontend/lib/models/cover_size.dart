/// A thumbnail the server makes of a cover.
enum CoverSize {
  small(128),
  large(512);

  const CoverSize(this.pixels);
  final int pixels;

  /// The thumbnail for a cover whose longer side is drawn [physicalPixels]
  /// long: [small] up to its own width, else [large]. An unknown (null) length
  /// gets [large].
  static CoverSize forWidth(int? physicalPixels) =>
      physicalPixels != null && physicalPixels <= small.pixels ? small : large;
}
