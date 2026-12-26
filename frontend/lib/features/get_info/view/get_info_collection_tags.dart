import 'package:flutter/widgets.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/get_info/view/get_info_measures.dart';
import 'package:frontend/features/get_info/view/name_places_section.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/muted_detail.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/section.dart';
import 'package:frontend/ui/design/sign.dart';

/// The tags that all tracks of an album or an artist can be given, below what
/// an edit of them reaches and what the server is doing with one.
class CollectionTags extends StatelessWidget {
  const CollectionTags(this.collection, this.state, this.commands, {super.key});

  /// What the page was opened for.
  final CollectionScope collection;
  final GetInfoCollectionState state;
  final GetInfoCommands commands;

  static const _compactLines = TagLayout([
    TagLine(['album']),
    TagLine(['album_artist']),
    TagLine(['genre']),
    TagLine(['year', 'date']),
  ]);

  static const _wideLines = TagLayout([
    TagLine(['album']),
    TagLine(['album_artist', 'genre']),
    TagLine(['year', 'date']),
  ]);

  /// A genre that differs needs the whole width.
  static const _wideMixedGenreLines = TagLayout([
    TagLine(['album', 'album_artist']),
    TagLine(['genre']),
    TagLine(['year', 'date']),
  ]);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: .stretch,
    children: [
      Section(switch (collection) {
        AlbumScope() => 'Album metadata',
        ArtistScope() => 'Artist',
      }),
      if (state.reach case final reach?) _ReachLine(reach),
      if (state.isServerSaving) ...[
        const StatusLine.running(serverIsSavingText),
        ProgressBar(label: serverIsSavingText, value: state.serverProgress),
        const SizedBox(height: GetInfoMeasures.belowProgress),
      ],
      _buildForm(),
      switch (collection) {
        AlbumScope() => const _AlbumNote(),
        ArtistScope() => switch (state.namePlaces) {
          final places? => NamePlacesSection(places),
          null => const SizedBox.shrink(),
        },
      },
    ],
  );

  Widget _buildForm() => TagForm(
    subject: collection,
    fields: state.tags,
    stored: state.stored,
    edit: state.edit,
    onChanged: commands.changeTag,
    compact: _compactLines,
    wide: state.mixed.containsKey('genre') ? _wideMixedGenreLines : _wideLines,
    mixed: state.mixed,
    helpers: _helpers,
    suggestions: state.suggestions,
    isReadOnly: !state.isEditing || state.isSaving,
  );

  Map<String, String> get _helpers => switch (collection) {
    AlbumScope() => {
      for (final tag in state.tags)
        if (state.mixed.containsKey(tag.key))
          tag.key:
              "Keeps each track's own ${tag.label.toLowerCase()} unless you "
              'type one here.',
    },
    // With the stored name, whatever is typed.
    ArtistScope() => {
      'artist':
          'Changes Artist and Album artist wherever they read '
          '“${state.stored['artist']}”.',
    },
  };
}

/// '>> Applies to all 11 tracks'.
class _ReachLine extends StatelessWidget {
  const _ReachLine(this.reach);

  final String reach;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) => Padding(
      padding: EdgeInsets.only(
        left: GetInfoMeasures.sentenceInset,
        top: layout.responsive(
          compact: GetInfoMeasures.aboveCompactReach,
          wide: GetInfoMeasures.aboveWideReach,
        ),
        bottom: layout.responsive(
          compact: GetInfoMeasures.belowCompactReach,
          wide: GetInfoMeasures.belowWideReach,
        ),
      ),
      child: _buildRow(context),
    ),
  );

  Widget _buildRow(BuildContext context) => Row(
    crossAxisAlignment: .start,
    spacing: context.osml.space(.md),
    children: [
      const ExcludeSemantics(
        child: Sign(.seeAll, label: 'Applies to', ink: .secondInk),
      ),
      Expanded(
        child: Text(
          reach,
          style: context.osml
              .type(.body)
              .copyWith(
                color: context.osml.color(.secondInk),
                fontWeight: FontWeight.w600,
              ),
        ),
      ),
    ],
  );
}

/// What an edit of an album leaves alone.
class _AlbumNote extends StatelessWidget {
  const _AlbumNote();

  static const _kept =
      'Each track keeps its own title, artist and track number.';

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (context, layout) => Padding(
      padding: EdgeInsets.only(
        left: GetInfoMeasures.sentenceInset,
        right: GetInfoMeasures.sentenceInset,
        top: layout.responsive(
          compact: GetInfoMeasures.aboveNote,
          wide: GetInfoMeasures.aboveWideNote,
        ),
        bottom: layout.responsive(compact: GetInfoMeasures.belowNote, wide: 0),
      ),
      child: MutedDetail(
        layout.responsive(
          compact: _kept,
          wide: "$_kept To change one track, open that track's Get info.",
        ),
        wideWidth: GetInfoMeasures.wideNoteWidth,
      ),
    ),
  );
}
