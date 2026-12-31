import 'package:frontend/models/app/value_equal.dart';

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

  /// What a screen reader says for the button: its [label], and the
  /// [offReason].
  String get spokenText => [label, ?offReason].join('\n');

  LibraryShuffle withBusy(bool isBusy) =>
      LibraryShuffle(label: label, offReason: offReason, isBusy: isBusy);

  @override
  List<Object?> get fields => [label, offReason, isBusy];
}
