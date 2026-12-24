import 'dart:typed_data';

import 'character_masks.dart';
import 'cover_print_job.dart';

/// Every character a cover is printed with.
final coverCharacters = <InkCharacter>{};

/// Prints the picture of [job] as a photocopy in typed characters: the tone of
/// a place picks the character, edges get strokes along them, and each
/// character has the full colour of the picture there, over a faint wash of it.
Uint8List printInFullColour(CoverPrintJob job) => throw UnimplementedError();
