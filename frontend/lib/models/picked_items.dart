import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/media_kind.dart';

/// What is picked in the lists of a page, of every kind together. What is not
/// known yet is null.
final class PickedItems extends ValueEqual {
  PickedItems({
    required Map<MediaKind, int> counts,
    required this.trackCount,
    required this.downloadedCount,
  }) : counts = Map.unmodifiable(counts);

  /// How many rows are picked of each kind. A kind without one is not in it.
  final Map<MediaKind, int> counts;

  /// How many tracks that is, each counted once.
  final int? trackCount;

  /// How many of those tracks have a finished download.
  final int? downloadedCount;

  @override
  List<Object?> get fields => [counts, trackCount, downloadedCount];
}
