import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';

/// One track of a [BatchEdit], as this device last saw it.
class BatchEditTrack extends ValueEqual {
  const BatchEditTrack({required this.uuidId, required this.baseRevision});

  final String uuidId;

  /// Null when unknown.
  final int? baseRevision;

  /// With the revision in [seen] for it, where an edit that started then has
  /// one.
  BatchEditTrack asSeen(Map<String, int?> seen) => seen.containsKey(uuidId)
      ? BatchEditTrack(uuidId: uuidId, baseRevision: seen[uuidId])
      : this;

  @override
  List<Object?> get fields => [uuidId, baseRevision];
}

/// One edit of every track of an album or an artist, saved all or nothing.
sealed class BatchEdit extends ValueEqual {
  BatchEdit({
    required this.batchId,
    required List<BatchEditTrack> tracks,
    required this.writeMode,
  }) : tracks = List.unmodifiable(tracks);

  /// The name the server knows this one batch by.
  final String batchId;

  CollectionScope get target;
  final List<BatchEditTrack> tracks;
  final EditWriteMode writeMode;
}

/// Gives each track the same values.
final class BatchFieldsEdit extends BatchEdit {
  BatchFieldsEdit({
    required super.batchId,
    required this.target,
    required super.tracks,
    required Map<String, Object?> values,
    required super.writeMode,
  }) : values = Map.unmodifiable(values);

  @override
  final CollectionScope target;

  /// The new value of each edited field; null clears it.
  final Map<String, Object?> values;

  @override
  List<Object?> get fields => [batchId, target, tracks, values, writeMode];
}

/// Gives an artist another name, on every track that has the old one as Artist
/// or Album artist.
final class ArtistRename extends BatchEdit {
  ArtistRename({
    required super.batchId,
    required this.target,
    required this.newName,
    required this.mergeWith,
    required super.tracks,
    required super.writeMode,
  });

  @override
  final ArtistScope target;

  final String newName;

  /// The artist who has the new name already and with whom the person agreed
  /// to merge; null for a plain rename.
  final ArtistScope? mergeWith;

  @override
  List<Object?> get fields => [
    batchId,
    target,
    newName,
    mergeWith,
    tracks,
    writeMode,
  ];
}

/// The artist who has the name another one was to get, when the person has not
/// agreed to merge the two.
typedef UnexpectedMerge = ({int artistId, String artistName});

/// Where a [BatchEdit] stands on the server.
sealed class BatchEditStatus extends ValueEqual {
  const BatchEditStatus();
}

/// What the server answers a [BatchEdit] it did not refuse at once.
sealed class BatchEditAnswer extends BatchEditStatus {
  const BatchEditAnswer();
}

/// The server took it and saves it later, in the background.
final class BatchEditRunning extends BatchEditAnswer {
  const BatchEditRunning({this.progress});

  /// 0 to 1; null when the answer does not say.
  final double? progress;

  @override
  List<Object?> get fields => [progress];
}

/// It is saved.
final class BatchEditSaved extends BatchEditAnswer {
  BatchEditSaved({
    required Map<String, int> revisions,
    required Set<String> unwritten,
    this.filesLeft,
  }) : revisions = Map.unmodifiable(revisions),
       unwritten = Set.unmodifiable(unwritten);

  /// The new revision of each changed track.
  final Map<String, int> revisions;

  /// The tracks whose file does not hold the edit: it is still to be written,
  /// or never will be, as after an edit that leaves the files alone.
  final Set<String> unwritten;

  /// How many files are still to be written; null when the answer does not
  /// say.
  final int? filesLeft;

  @override
  List<Object?> get fields => [revisions, unwritten, filesLeft];
}

/// It was refused after the server had taken it, and nothing was changed.
final class BatchEditRefused extends BatchEditStatus {
  const BatchEditRefused(this.error);

  /// What sending it would have thrown, had it been refused at once.
  final ApiException error;

  @override
  List<Object?> get fields => [error.statusCode, error.message, error.servedBy];
}
