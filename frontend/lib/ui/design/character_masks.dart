import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'press.dart';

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
  }) : _starts = {
         for (final (index, character) in characters.indexed)
           character: index * width * height,
       };

  /// The pixels of each mask. The middle of the character is in its middle.
  final int width;
  final int height;

  final Uint8List ink;

  final Map<InkCharacter, int> _starts;

  /// Where in [ink] the mask of [character] begins.
  int startOf(InkCharacter character) => _starts[character]!;
}

/// Draws the masks of its characters once for each type size and keeps them
/// until the fonts change. Whoever holds it disposes of it.
class KeptMasks {
  KeptMasks(this._characters) {
    PaintingBinding.instance.systemFonts.addListener(_drop);
  }

  final Set<InkCharacter> _characters;
  final _kept = <double, Future<CharacterMasks>>{};

  /// The masks in the type size [size], in pixels.
  Future<CharacterMasks> of(double size) =>
      _kept[size] ??= _draw(size).onError<Object>((error, stack) {
        _drop();
        Error.throwWithStackTrace(error, stack);
      });

  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_drop);
    _drop();
  }

  void _drop() => _kept.clear();

  Future<CharacterMasks> _draw(double size) async {
    final width = 2 * (size * 0.5).ceil();
    final height = 2 * (size * 0.75).ceil();
    final sheet = printImage(
      Offset.zero & Size(width * 1.0, height * 1.0 * _characters.length),
      1,
      (press) {
        for (final (index, (character, weight)) in _characters.indexed) {
          press.type(
            character,
            Offset(width / 2, height * (index + 0.5)),
            size: size,
            weight: weight,
            color: const Color(0xFFFFFFFF),
          );
        }
      },
    );
    final ByteData? pixels;
    try {
      pixels = await sheet.toByteData(format: ui.ImageByteFormat.rawRgba);
    } finally {
      sheet.dispose();
    }
    if (pixels == null) throw StateError('the masks could not be read');
    final ink = Uint8List(width * height * _characters.length);
    for (var pixel = 0; pixel < ink.length; pixel++) {
      ink[pixel] = pixels.getUint8(pixel * 4 + 3);
    }
    return CharacterMasks(
      characters: _characters,
      width: width,
      height: height,
      ink: ink,
    );
  }
}
