import 'dart:typed_data';

/// A character of the text typeface and the weight it is typed in.
typedef InkCharacter = (String, double);

/// Characters as masks: how much ink each pixel of a character takes, from 0 to
/// 255. They are plain bytes, so an isolate that cannot draw can print them.
class CharacterMasks {
  /// [ink] holds the masks one after the other, row by row, in the order of
  /// [characters].
  CharacterMasks({
    required Iterable<InkCharacter> characters,
    required this.width,
    required this.height,
    required this.ink,
  });

  /// The pixels of each mask. The middle of the character is in its middle.
  final int width;
  final int height;

  final Uint8List ink;

  /// Where in [ink] the mask of [character] begins.
  int startOf(InkCharacter character) => throw UnimplementedError();
}

/// Draws the masks of its characters once for each type size and keeps them
/// until the fonts change. Whoever holds it disposes of it.
class KeptMasks {
  KeptMasks(Set<InkCharacter> characters);

  /// The masks in the type size [size], in pixels.
  Future<CharacterMasks> of(double size) => throw UnimplementedError();

  void dispose() {}
}
