/// The bodies the app sends for a reviewed upload item
/// (`backend/app/models/uploads.py`).
library;

/// The duplicates the user chose to import anyway
/// (`acknowledged_duplicates`).
class AcknowledgedDuplicates {
  const AcknowledgedDuplicates({
    this.libraryTracks = const {},
    this.stagedItems = const {},
  });
  static const none = AcknowledgedDuplicates();
  final Set<String> libraryTracks;
  final Set<String> stagedItems;
  bool get isEmpty => libraryTracks.isEmpty && stagedItems.isEmpty;

  /// Sorted lists, so the same set always encodes to the same text.
  Map<String, dynamic> toJson() => {
    'library_tracks': libraryTracks.toList()..sort(),
    'staged_items': stagedItems.toList()..sort(),
  };
}

/// `POST .../commit` body, without the operation id (added by the durable
/// submission layer). Canonical: edit keys are sorted and the ack sets are
/// sorted, so the same request always freezes to the same text.
class CommitBody {
  const CommitBody({
    required this.baseReviewVersion,
    required this.edits,
    required this.writeTags,
    required this.acknowledged,
    this.useFileTags = false,
  });
  final int baseReviewVersion;

  /// Field key to new value; an explicit null (clear the field) is kept.
  final Map<String, Object?> edits;
  final bool writeTags;
  final AcknowledgedDuplicates acknowledged;

  /// Import the file's own tags, not those typed for an earlier, failed try.
  final bool useFileTags;

  Map<String, dynamic> toJson() {
    final keys = edits.keys.toList()..sort();
    return {
      'base_review_version': baseReviewVersion,
      'edits': {for (final k in keys) k: edits[k]},
      'write_tags': writeTags,
      'acknowledged_duplicates': acknowledged.toJson(),
      if (useFileTags) 'use_file_tags': true,
    };
  }
}

/// `POST .../resolve-duplicate` body, without the operation id.
class ResolveDuplicateBody {
  const ResolveDuplicateBody({
    required this.expectedReviewVersion,
    required this.existingTrackUuid,
  });
  final int expectedReviewVersion;
  final String existingTrackUuid;
  Map<String, dynamic> toJson() => {
    'expected_review_version': expectedReviewVersion,
    'existing_track_uuid': existingTrackUuid,
  };
}
