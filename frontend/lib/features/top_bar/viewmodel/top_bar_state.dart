import 'package:frontend/models/app/value_equal.dart';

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

/// The button that plays the whole library in a random order.
final class LibraryShuffle extends ValueEqual {
  const LibraryShuffle({
    required this.label,
    this.offReason,
    this.isBusy = false,
  });

  /// 'Shuffle library', or offline 'Shuffle downloaded'.
  final String label;

  /// Why nothing can be played now, a sentence. Null while the button is on,
  /// and while it is not known yet whether anything can.
  final String? offReason;

  /// Whether the queue is being made.
  final bool isBusy;

  @override
  List<Object?> get fields => [label, offReason, isBusy];
}
