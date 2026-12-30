import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_shuffle.dart';

/// What the wide top bar says and offers beside the links.
final class TopBarState extends ValueEqual {
  const TopBarState({required this.isOffline, this.trackCount, this.shuffle});

  /// A blocked server counts as offline too.
  final bool isOffline;

  /// How many tracks the library has. Null while that is not known, which is
  /// until the library was synced completely once, and null offline.
  final int? trackCount;

  /// Null while the library on this device has no tracks, or has not been read.
  final LibraryShuffle? shuffle;

  @override
  List<Object?> get fields => [isOffline, trackCount, shuffle];
}
