import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_single_note.dart';
import 'package:frontend/features/get_info/view/get_info_words.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/section.dart';

/// 'Metadata': the tags of a track.
class TrackTags extends StatelessWidget {
  const TrackTags(this.track, this.state, this.commands, {super.key});

  final TrackScope track;
  final GetInfoState state;
  final GetInfoCommands commands;

  static const _compactLines = TagLayout([
    TagLine(['title']),
    TagLine(['artist']),
    TagLine(['album_artist']),
    TagLine(['album']),
    TagLine(['genre']),
    TagLine(['year', 'date']),
    TagLine(['track_number', 'disc_number']),
  ]);

  static const _wideLines = TagLayout([
    TagLine(['title']),
    TagLine(['artist', 'album_artist']),
    TagLine(['album', 'genre']),
    TagLine(['year', 'date']),
    TagLine(['track_number', 'disc_number']),
  ]);

  /// What stands in the empty fields of a single.
  static const _singleHints = {'album': 'No album', 'date': 'unknown'};

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      const Section('Metadata'),
      const SizedBox(height: 8),
      TagForm(
        subject: track.track.uuidId,
        fields: trackTagFields(state.tags),
        stored: trackTagValues(state),
        edit: state.edit,
        onChanged: commands.changeTag,
        compact: _compactLines,
        wide: _wideLines,
        hints: state.isSingle ? _singleHints : const {},
        suggestions: state.suggestions,
        isReadOnly: !state.isEditing || state.isSaving,
      ),
      if (state.isSingle) const SingleNote(),
    ],
  );
}
