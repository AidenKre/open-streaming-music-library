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
