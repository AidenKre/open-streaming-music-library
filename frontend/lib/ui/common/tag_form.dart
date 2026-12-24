import 'package:flutter/widgets.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/metadata_edit.dart';

/// The fields of a [TagForm] that stand beside each other, from the left and
/// equally wide.
class TagLine {
  const TagLine(this.keys, {this.indent = 0});

  /// By [FieldDescriptor.key]. One that the form has no field for is left out.
  final List<String> keys;

  /// Room left free before the first field, for a cover the page puts there.
  final double indent;
}

/// In what lines a [TagForm] of one width puts its fields.
class TagLayout {
  const TagLayout(this.lines, {this.isTight = false});

  /// From the top. A field that none of them names follows below, on a line of
  /// its own, in the order of [TagForm.fields].
  final List<TagLine> lines;

  /// Whether the lines stand close to each other, for a page with much else on
  /// it.
  final bool isTight;
}

/// What the user may be about to type in the field [key]: the [texts] that a
/// list below it offers.
typedef TagSuggestions = ({String key, List<String> texts});

/// The tags of a track, or of many at once, in a field each.
///
/// The caller keeps the [edit] and gives it back with each change. A field that
/// is not in it shows what is stored; one that was emptied is in it with null
/// and stays empty.
class TagForm extends StatefulWidget {
  const TagForm({
    super.key,
    required this.fields,
    required this.stored,
    required this.edit,
    required this.onChanged,
    required this.compact,
    this.wide,
    this.hints = const {},
    this.suggestions,
    this.isReadOnly = false,
  });

  /// What can be edited, as the server lists it. One that is not
  /// [FieldDescriptor.editable] is shown and cannot be typed in.
  final List<FieldDescriptor> fields;

  /// The value before the edit, by [FieldDescriptor.key]; null or none for a
  /// tag that is not known.
  final Map<String, Object?> stored;

  final MetadataEdit edit;

  /// Called for each change the user makes, with the [FieldDescriptor.key] of
  /// the field and its new value: an [int] for a number or a year, else the
  /// text as it was typed, and null for a field that was emptied.
  final void Function(String key, Object? value) onChanged;

  final TagLayout compact;

  /// For a wide window; null for the lines of [compact].
  final TagLayout? wide;

  /// By [FieldDescriptor.key], what stands greyed in an empty field that is not
  /// in the [edit]: 'Tracks have multiple genres: Ambient, Folk'. It is on one
  /// line and ends with an ellipsis where that is too short.
  final Map<String, String> hints;

  /// Null while there are none.
  final TagSuggestions? suggestions;

  /// Whether nothing can be typed in, in any field.
  final bool isReadOnly;

  @override
  State<TagForm> createState() => _TagFormState();
}

class _TagFormState extends State<TagForm> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
