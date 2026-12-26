import 'package:flutter/widgets.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/ui/common/tag_input_formatter.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/text_field.dart';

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

/// The tags of a track, or of many at once, in a field each.
///
/// The caller keeps the [edit] and gives it back with each change. A field that
/// is not in it shows what is stored; one that was emptied is in it with null
/// and stays empty.
class TagForm extends StatefulWidget {
  const TagForm({
    super.key,
    required this.subject,
    required this.fields,
    required this.stored,
    required this.edit,
    required this.onChanged,
    required this.compact,
    this.wide,
    this.hints = const {},
    this.mixed = const {},
    this.helpers = const {},
    this.suggestions,
    this.isReadOnly = false,
  });

  /// What the tags are of: the ID of a track or a file, or the scope of many.
  /// With another one, by `==`, every field starts anew, without the focus and
  /// with nothing to undo.
  final Object subject;

  /// What can be edited, as the server lists it. One that is not
  /// [FieldDescriptor.editable] is shown and cannot be typed in.
  final List<FieldDescriptor> fields;

  /// The value before the edit, by [FieldDescriptor.key]; null or none for a
  /// tag that is not known. A number may be a text such as '2 of 11' only where
  /// [isReadOnly]: typed into, it would be no number.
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

  /// By [FieldDescriptor.key], what stands in an untouched field whose tracks
  /// differ. It is shown whole, unlike one of the [hints].
  final Map<String, String> mixed;

  /// By [FieldDescriptor.key], a line below the field.
  final Map<String, String> helpers;

  /// Null while there are none.
  final TagSuggestions? suggestions;

  /// Whether the form only shows the tags. Its fields look as if they could be
  /// typed in, also one that is not [FieldDescriptor.editable].
  final bool isReadOnly;

  @override
  State<TagForm> createState() => _TagFormState();
}

class _TagFormState extends State<TagForm> {
  static const _tightGap = 2.0;
  static const _gap = 14.0;

  /// By the key of the field. With them a field keeps its text, its caret and
  /// the focus when it moves to another line.
  final _places = <String, GlobalKey>{};

  @override
  void didUpdateWidget(TagForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.subject != oldWidget.subject) _places.clear();
  }

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) {
      final form = layout.responsive(
        compact: widget.compact,
        wide: widget.wide,
      );
      final fields = {for (final field in widget.fields) field.key: field};
      return Column(
        mainAxisSize: .min,
        crossAxisAlignment: .stretch,
        spacing: form.isTight ? _tightGap : _gap,
        children: [
          for (final line in _linesOf(form))
            if (line.keys.any(fields.containsKey))
              Padding(
                padding: .only(left: line.indent),
                child: _buildLine([
                  for (final key in line.keys) ?fields[key],
                ], spacing: layout.responsive(compact: 16, wide: 12)),
              ),
        ],
      );
    },
  );

  Iterable<TagLine> _linesOf(TagLayout layout) {
    final named = {for (final line in layout.lines) ...line.keys};
    return layout.lines.followedBy([
      for (final field in widget.fields)
        if (!named.contains(field.key)) TagLine([field.key]),
    ]);
  }

  Widget _buildLine(List<FieldDescriptor> fields, {required double spacing}) =>
      Row(
        // The frames are level beside a long value, which wraps where it can
        // only be read, and beside a line below a field, and elsewhere beside
        // a label of two lines.
        crossAxisAlignment:
            fields.any(_isReadOnly) ||
                fields.any((field) => widget.helpers.containsKey(field.key))
            ? .start
            : .end,
        spacing: spacing,
        children: [
          for (final field in fields) Expanded(child: _buildField(field)),
        ],
      );

  bool _isReadOnly(FieldDescriptor field) =>
      widget.isReadOnly || !field.editable;

  Widget _buildField(FieldDescriptor field) {
    final key = field.key;
    final suggestions = widget.suggestions;
    return _TagField(
      key: _places.putIfAbsent(key, GlobalKey.new),
      field: field,
      value: widget.edit.effective(key, widget.stored[key]),
      isEdited: widget.edit.isTouched(key),
      hint: widget.mixed[key] ?? widget.hints[key],
      isHintContent: widget.mixed.containsKey(key),
      helper: widget.helpers[key],
      suggestions: suggestions != null && suggestions.key == key
          ? suggestions.texts
          : const [],
      enabled: field.editable || widget.isReadOnly,
      isReadOnly: _isReadOnly(field),
      onChanged: (value) => widget.onChanged(key, value),
    );
  }
}

class _TagField extends StatefulWidget {
  const _TagField({
    super.key,
    required this.field,
    required this.value,
    required this.isEdited,
    required this.hint,
    required this.isHintContent,
    required this.helper,
    required this.suggestions,
    required this.enabled,
    required this.isReadOnly,
    required this.onChanged,
  });

  final FieldDescriptor field;
  final Object? value;
  final bool isEdited;
  final String? hint;
  final bool isHintContent;
  final String? helper;
  final List<String> suggestions;
  final bool enabled;
  final bool isReadOnly;
  final ValueChanged<Object?> onChanged;

  @override
  State<_TagField> createState() => _TagFieldState();
}

class _TagFieldState extends State<_TagField> {
  /// The server takes every number of so many digits, and a text of so many
  /// characters.
  static const _mostDigitsOfNumber = 9;
  static const _mostCharacters = 1000;

  /// The last text the user made, for a number that is typed as '007'.
  String? _typed;

  TagInputFormatter get _formatter => switch (widget.field.valueType) {
    'year' => .year(),
    'int' => .number(_mostDigitsOfNumber),
    _ => .text(_mostCharacters),
  };

  bool get _isNumber => _formatter.isNumber;

  Object? _valueOf(String text) {
    if (text.isEmpty) return null;
    return _isNumber ? int.tryParse(text) : text;
  }

  String get _text {
    final (typed, value) = (_typed, widget.value);
    final isTyped = widget.isEdited && typed != null;
    if (isTyped && _valueOf(typed) == value) return typed;
    return value?.toString() ?? '';
  }

  void _change(String text) {
    _typed = text;
    widget.onChanged(_valueOf(text));
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      label: widget.field.label,
      hint: widget.isEdited ? null : widget.hint,
      hintIsContent: widget.isHintContent && !widget.isEdited,
      helper: widget.helper,
      text: _text,
      onChanged: _change,
      enabled: widget.enabled,
      isReadOnly: widget.isReadOnly,
      keyboard: _isNumber ? .number : .text,
      inputFormatters: [_formatter],
      autocorrect: false,
      suggestions: widget.suggestions,
    );
  }
}
