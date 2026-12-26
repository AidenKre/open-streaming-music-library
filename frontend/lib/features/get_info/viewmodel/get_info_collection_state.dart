import 'package:frontend/features/get_info/viewmodel/get_info_state.dart';
import 'package:frontend/models/ui/collection_facts.dart';

/// What is said while the server saves an edit in the background.
const serverIsSavingText = 'The server is saving the changes.';

/// The Get info page of an album or an artist. An edit of it changes every one
/// of its tracks.
final class GetInfoCollectionState extends GetInfoEditState {
  GetInfoCollectionState({
    required super.status,
    required super.tabName,
    required this.title,
    required this.artist,
    required this.fileCount,
    required this.facts,
    required super.tags,
    required super.stored,
    required Map<String, String> mixed,
    required super.edit,
    required super.suggestions,
    required super.isEditing,
    required super.isSaving,
    required super.hasUnsavedChanges,
    required super.writesFile,
    required super.offersEdit,
    required super.offersConvert,
    required this.reach,
    required this.namePlaces,
    required this.isServerSaving,
    required this.serverProgress,
  }) : mixed = Map.unmodifiable(mixed);

  /// Of the album or artist the tracks are under now, which can be another one
  /// than the page was opened for. As a person reads it; null until it is read,
  /// and once it is gone.
  final String? title;

  /// The artist of an album, as a person reads it; null for an artist and when
  /// it is not known.
  final String? artist;

  /// How many files on the server a save can rewrite: a WAV file never is.
  final int fileCount;

  /// Null as [title] is.
  final CollectionFacts? facts;

  /// What stands for the value of a tag that differs among the tracks, by its
  /// key: 'Tracks have multiple genres: Ambient, Folk'. Such a tag has no value
  /// in `stored`, and each track keeps its own unless one is typed.
  final Map<String, String> mixed;

  /// Which tracks an edit changes, as a person reads it: 'Applies to all 11
  /// tracks'. Null as [title] is.
  final String? reach;

  /// Where a new name of the artist shows; null for an album, and as [title]
  /// is.
  final NamePlaces? namePlaces;

  /// Whether the server is saving an edit of it in the background.
  final bool isServerSaving;

  /// 0 to 1, of that edit; null while the server has not said, and without one.
  final double? serverProgress;

  @override
  List<Object?> get fields => [
    ...super.fields,
    title,
    artist,
    fileCount,
    facts,
    mixed,
    reach,
    namePlaces,
    isServerSaving,
    serverProgress,
  ];
}
