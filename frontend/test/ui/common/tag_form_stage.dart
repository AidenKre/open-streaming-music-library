import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/text_field.dart';

/// A page with a [TagForm]: it keeps the edit and gives it back.
class TagFormPage extends ChangeNotifier {
  TagFormPage({
    this.subject = 't1',
    required this.fields,
    this.stored = const {},
    this.compact = const TagLayout([]),
    this.wide,
    this.hints = const {},
    this.mixed = const {},
    this.helpers = const {},
    this.suggestions,
    this.isReadOnly = false,
  });

  Object subject;
  List<FieldDescriptor> fields;
  Map<String, Object?> stored;
  TagLayout compact;
  TagLayout? wide;
  Map<String, String> hints;
  Map<String, String> mixed;
  Map<String, String> helpers;
  TagSuggestions? suggestions;
  bool isReadOnly;

  MetadataEdit edit = const MetadataEdit.empty();

  /// Builds the form anew after [change].
  void rebuild([VoidCallback? change]) {
    change?.call();
    notifyListeners();
  }

  late final Widget form = ListenableBuilder(
    listenable: this,
    builder: (_, _) => TagForm(
      subject: subject,
      fields: fields,
      stored: stored,
      edit: edit,
      onChanged: (key, value) => rebuild(() => edit = edit.set(key, value)),
      compact: compact,
      wide: wide,
      hints: hints,
      mixed: mixed,
      helpers: helpers,
      suggestions: suggestions,
      isReadOnly: isReadOnly,
    ),
  );
}

/// The field with [label] above it.
Finder fieldLabelled(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.label == label,
);

/// The labels of all fields shown.
List<String?> labelsOfFields(WidgetTester tester) => [
  for (final field in tester.widgetList<TextField>(find.byType(TextField)))
    field.label,
];

const titleField = FieldDescriptor(
  key: 'title',
  label: 'Title',
  valueType: 'text',
);
const artistField = FieldDescriptor(
  key: 'artist',
  label: 'Artist',
  valueType: 'text',
);
const albumField = FieldDescriptor(
  key: 'album',
  label: 'Album',
  valueType: 'text',
);
const albumArtistField = FieldDescriptor(
  key: 'album_artist',
  label: 'Album artist',
  valueType: 'text',
);
const yearField = FieldDescriptor(
  key: 'year',
  label: 'Year',
  valueType: 'year',
);
const dateField = FieldDescriptor(
  key: 'date',
  label: 'Release date',
  valueType: 'text',
);
const genreField = FieldDescriptor(
  key: 'genre',
  label: 'Genre',
  valueType: 'text',
);
const trackField = FieldDescriptor(
  key: 'track_number',
  label: 'Track',
  valueType: 'int',
);
const discField = FieldDescriptor(
  key: 'disc_number',
  label: 'Disc',
  valueType: 'int',
);

/// In the order the server lists them, which is not that of any layout.
const trackFields = [
  titleField,
  artistField,
  albumField,
  albumArtistField,
  yearField,
  dateField,
  genreField,
  trackField,
  discField,
];
