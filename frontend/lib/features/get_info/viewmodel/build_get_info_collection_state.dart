import 'package:frontend/features/get_info/viewmodel/get_info_collection_reading.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_collection_state.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_editor.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:frontend/models/ui/collection_info.dart';

/// The state of the Get info page of an album or an artist from what the model
/// says ([reading]) and what the page holds itself.
GetInfoCollectionState buildGetInfoCollectionState(
  GetInfoCollectionReading reading,
  TagEditing editing,
) {
  final GetInfoCollectionReading(:info, :tags, :serverSave) = reading;
  final (:stored, :mixed) = _valuesOf(reading, editing.justSaved);
  return GetInfoCollectionState(
    status: reading.status,
    tabName: reading.tabName,
    title: info == null ? null : _titleOf(info, editing.justSaved),
    artist: info is AlbumInfo ? _artistOf(info, editing.justSaved) : null,
    editedCount: info?.editedTracks.length ?? 0,
    fileCount: info == null ? 0 : writableFilesOf(info),
    facts: info?.facts,
    tags: tags,
    stored: stored,
    mixed: mixed,
    edit: editing.edit,
    suggestions: editing.suggestions,
    isEditing: editing.isEditing,
    isSaving: editing.isSaving,
    hasUnsavedChanges: editing.edit.changesFrom(stored).isNotEmpty,
    writesFile: editing.writesFile ?? false,
    // A name that no track has any more cannot be renamed.
    offersEdit: tags.isNotEmpty && info!.editedTracks.isNotEmpty,
    offersConvert: reading.offersConvert,
    reach: info == null ? null : _reachOf(info),
    namePlaces: info is ArtistInfo ? info.namePlaces : null,
    isServerSaving: serverSave != null,
    serverProgress: serverSave?.progress,
  );
}

String _titleOf(CollectionInfo info, MetadataEdit justSaved) {
  final key = switch (info) {
    AlbumInfo() => 'album',
    ArtistInfo() => 'artist',
  };
  return savedName(justSaved.values[key] as String?) ?? info.title;
}

String? _artistOf(AlbumInfo info, MetadataEdit justSaved) =>
    savedName(justSaved.values['album_artist'] as String?) ?? info.album.artist;

String _reachOf(CollectionInfo info) {
  final count = info.editedTracks.length;
  final tracks = countText(count, '1 track', 'tracks');
  return switch (info) {
    AlbumInfo() when count == 1 => 'Applies to 1 track',
    AlbumInfo() => 'Applies to all $tracks',
    ArtistInfo() => 'Renames the artist on $tracks',
  };
}

/// The value of each tag that all tracks share, and what stands for the others.
/// [justSaved] is an edit that is stored already and may not be in [reading]
/// yet.
({Map<String, Object?> stored, Map<String, String> mixed}) _valuesOf(
  GetInfoCollectionReading reading,
  MetadataEdit justSaved,
) {
  final saved = withYearAndDate(justSaved.toPayload());
  final stored = <String, Object?>{};
  final mixed = <String, String>{};
  for (final FieldDescriptor(:key) in reading.tags) {
    final values = saved.containsKey(key)
        ? {saved[key]}
        : _valuesAmongTracks(key, reading.info!);
    if (values.length == 1) {
      stored[key] = values.single;
    } else {
      mixed[key] = _mixedText(key, values.nonNulls);
    }
  }
  return (stored: stored, mixed: mixed);
}

/// An empty text is no value, as none is.
Set<Object?> _valuesAmongTracks(String key, CollectionInfo info) =>
    switch (info) {
      ArtistInfo(:final name) => {name},
      AlbumInfo(:final editedTracks) => {
        for (final track in editedTracks)
          switch (track.editableValue(key)) {
            '' => null,
            final value => value,
          },
      },
    };

/// [values] are those of the tracks that have one.
String _mixedText(String key, Iterable<Object> values) {
  final (one, several) = albumTagNames[key]!;
  return values.length == 1
      ? 'Only some tracks have $one: ${values.single}'
      : 'Tracks have multiple $several: ${values.join(', ')}';
}
