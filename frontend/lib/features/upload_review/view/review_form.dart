import 'package:flutter/widgets.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/ui/common/switch_with_note.dart';
import 'package:frontend/ui/common/tag_form.dart';

/// The tags that the drawn form has; all others stand below the page's drawn
/// parts.
final _drawn = {for (final line in ReviewTags._wide.lines) ...line.keys};

/// Title, artist, album, year and track number. On a compact layout the first
/// two leave room for the picture.
class ReviewTags extends StatelessWidget {
  const ReviewTags(this.state, this.commands, {super.key});

  final UploadReviewState state;
  final UploadReviewCommands commands;

  static const _besidePicture = 110.0;

  static const _compact = TagLayout([
    TagLine(['title'], indent: _besidePicture),
    TagLine(['artist'], indent: _besidePicture),
    TagLine(['album']),
    TagLine(['year', 'track_number'], flex: [170, 176]),
  ], isTight: true);

  static const _wide = TagLayout([
    TagLine(['title']),
    TagLine(['artist']),
    TagLine(['album']),
    TagLine(['year']),
    TagLine(['track_number']),
  ]);

  @override
  Widget build(BuildContext context) => _form(
    state,
    commands,
    [
      for (final field in state.tags)
        if (_drawn.contains(field.key)) field,
    ],
    compact: _compact,
    wide: _wide,
  );
}

/// The tags that the server lists beside the drawn ones.
class ReviewOtherTags extends StatelessWidget {
  const ReviewOtherTags(this.state, this.commands, {super.key});

  final UploadReviewState state;
  final UploadReviewCommands commands;

  static const _lines = [
    TagLine(['date', 'disc_number']),
  ];

  @override
  Widget build(BuildContext context) => _form(
    state,
    commands,
    [
      for (final field in state.tags)
        if (!_drawn.contains(field.key)) field,
    ],
    compact: const TagLayout(_lines, isTight: true),
    wide: const TagLayout(_lines),
  );
}

/// The tags [fields] of the file on screen.
TagForm _form(
  UploadReviewState state,
  UploadReviewCommands commands,
  List<FieldDescriptor> fields, {
  required TagLayout compact,
  required TagLayout wide,
}) {
  final file = state.file!;
  return TagForm(
    subject: file.shown.itemUuid,
    fields: fields,
    stored: state.stored,
    edit: state.edit,
    onChanged: commands.changeTag,
    compact: compact,
    wide: wide,
    suggestions: state.suggestions,
    isReadOnly: !file.isEditable,
  );
}

/// Whether the import writes the tags into the imported file too.
class ReviewSwitch extends StatelessWidget {
  const ReviewSwitch(
    this.state,
    this.commands, {
    super.key,
    required this.isCompact,
  });

  final UploadReviewState state;
  final UploadReviewCommands commands;
  final bool isCompact;

  @override
  Widget build(BuildContext context) => SwitchWithNote(
    name: 'Write these tags into the imported file',
    note: state.tagWriting.text,
    isOn: state.tagWriting.isOn,
    enabled: state.tagWriting.canChange,
    onChanged: (isOn) => commands.setWritesTags(writesTags: isOn),
    isSwitchBesideNote: isCompact,
  );
}
