import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';

/// The key in [BatchEdit.values] that gives the artist of an [ArtistScope]
/// another name, on every track that has the old one as Artist or Album
/// artist. It stands alone.
const newArtistNameField = 'new_artist_name';

/// One track of a [BatchEdit], as this device last saw it.
class BatchEditTrack extends ValueEqual {
  const BatchEditTrack({required this.uuidId, required this.baseRevision});

  final String uuidId;

  /// Null when unknown.
  final int? baseRevision;

  @override
  List<Object?> get fields => [uuidId, baseRevision];
}

/// One edit of every track of an album or an artist, saved all or nothing.
class BatchEdit extends ValueEqual {
  BatchEdit({
    required this.batchId,
    required this.target,
    required List<BatchEditTrack> tracks,
    required Map<String, Object?> values,
    required this.writeMode,
  }) : tracks = List.unmodifiable(tracks),
       values = Map.unmodifiable(values);

  /// The name the server knows this one batch by.
  final String batchId;

  final CollectionScope target;
  final List<BatchEditTrack> tracks;

  /// The new value of each edited field; null clears it.
  final Map<String, Object?> values;

  final EditWriteMode writeMode;

  @override
  List<Object?> get fields => [batchId, target, tracks, values, writeMode];
}

/// What the server says of a [BatchEdit] it did not refuse.
sealed class BatchEditAnswer extends ValueEqual {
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
