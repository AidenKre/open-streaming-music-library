import 'package:frontend/models/app/value_equal.dart';

/// How an album or an artist stands with this device, or a single track on a
/// card. For such a track read 'its tracks' as the track itself; it is
/// downloading with unknown counts.
sealed class CollectionDownload extends ValueEqual {
  const CollectionDownload();

  @override
  List<Object?> get fields => const [];
}

/// Not all of its tracks are saved, and none is on its way. Also while that is
/// not known.
final class CollectionNotDownloaded extends CollectionDownload {
  const CollectionNotDownloaded();
}

/// Tracks of it are on their way.
final class CollectionDownloading extends CollectionDownload {
  const CollectionDownloading({required this.counts});

  /// How many of its tracks are saved, of all it has. Null while that is not
  /// known.
  final ({int saved, int total})? counts;

  @override
  List<Object?> get fields => [counts];
}

/// Every track of it is saved.
final class CollectionDownloaded extends CollectionDownload {
  const CollectionDownloaded();
}
