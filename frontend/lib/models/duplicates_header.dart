import 'package:frontend/models/app/value_equal.dart';

/// What the header of Possible duplicates says for one summary of the server.
final class DuplicatesHeader extends ValueEqual {
  const DuplicatesHeader({
    this.toolMissing,
    this.scanLine,
    this.notes = const [],
    this.outcome,
  });

  /// That the server has no fingerprint tool; null when it has one.
  final String? toolMissing;

  /// "Checked X of Y tracks"; null once all are checked, and when the counts
  /// are unknown.
  final String? scanLine;

  /// Tracks that failed, and tracks that can't be compared by design.
  final List<String> notes;

  /// "No duplicates" (only when the scan's coverage allows it) or "No exact
  /// copies found" (no fingerprinter); null when nothing may be claimed.
  final String? outcome;

  @override
  List<Object?> get fields => [toolMissing, scanLine, notes, outcome];
}
