import 'package:frontend/models/app/value_equal.dart';

/// What is said where the server does not compare files by sound.
const exactCopiesOnlyText = 'Only exact copies are detected on this server';

/// What the header of Possible duplicates says for one summary of the server.
final class DuplicatesHeader extends ValueEqual {
  const DuplicatesHeader({
    this.exactCopiesOnly,
    this.scanLine,
    this.notes = const [],
    this.outcome,
  });

  /// That only exact copies are detected; null when the server compares by
  /// sound.
  final String? exactCopiesOnly;

  /// "Checked X of Y tracks"; null when the counts are unknown.
  final String? scanLine;

  /// Tracks that failed, and tracks that can't be compared by design.
  final List<String> notes;

  /// "No duplicates" (only when the scan's coverage allows it) or "No exact
  /// copies found" (exact copies only); null when nothing may be claimed.
  final String? outcome;

  @override
  List<Object?> get fields => [exactCopiesOnly, scanLine, notes, outcome];
}
