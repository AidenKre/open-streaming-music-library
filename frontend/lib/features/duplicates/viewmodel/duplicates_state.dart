import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/duplicate_pair_status.dart';
import 'package:frontend/models/duplicates_header.dart';

const duplicatesLoadFailedMessage = "Couldn't load possible duplicates.";

const duplicatesPageFailedMessage = "Couldn't load more pairs.";

const duplicatesSummaryFailedMessage = "Couldn't load the scan status.";

/// Possible duplicates, one pair at a time.
final class DuplicatesState extends ValueEqual {
  const DuplicatesState({
    required this.syncLine,
    required this.summaryStatus,
    required this.header,
    required this.filter,
    required this.openCount,
    required this.dismissedCount,
    required this.status,
    required this.pair,
    required this.position,
    required this.canGoPrevious,
    required this.canGoNext,
    required this.moreStatus,
    required this.isOffline,
    required this.areDeletionsKnown,
  });

  final SyncLine syncLine;

  /// Of the [header] and the counts. Ready once they were read, and it stays so
  /// while they are read again.
  final LoadStatus summaryStatus;

  /// Null until it was read.
  final DuplicatesHeader? header;

  /// The list on screen.
  final DuplicatePairStatus filter;

  /// Null while it is not known.
  final int? openCount;

  /// Null while it is not known.
  final int? dismissedCount;

  /// Ready while there is a [pair], also while the list is read again.
  final LoadStatus status;

  final DuplicatePair? pair;

  /// The place of [pair] on the list, from 1; null without one.
  final int? position;

  final bool canGoPrevious;
  final bool canGoNext;

  /// Of what is read while [status] is not about it: loading for a further
  /// page, and an error for a read that failed.
  final LoadStatus moreStatus;

  final bool isOffline;

  /// Whether the server's unfinished deletions were read. Until then a copy may
  /// be one of them.
  final bool areDeletionsKnown;

  /// The number of pairs on the list on screen; null while it is not known.
  int? get count => switch (filter) {
    DuplicatePairStatus.open => openCount,
    DuplicatePairStatus.dismissed => dismissedCount,
  };

  bool get canRefresh => !isOffline;

  /// Whether [pair] can be set aside or restored.
  bool get canDecide => pair != null && !isOffline;

  @override
  List<Object?> get fields => [
    syncLine,
    summaryStatus,
    header,
    filter,
    openCount,
    dismissedCount,
    status,
    pair,
    position,
    canGoPrevious,
    canGoNext,
    moreStatus,
    isOffline,
    areDeletionsKnown,
  ];
}

final class DuplicatePair extends ValueEqual {
  const DuplicatePair({
    required this.id,
    required this.badge,
    required this.a,
    required this.b,
  });

  final String id;

  /// How sure the match is: 'Very likely same recording'.
  final String badge;

  final DuplicateCopy a;
  final DuplicateCopy b;

  @override
  List<Object?> get fields => [id, badge, a, b];
}

final class DuplicateCopy extends ValueEqual {
  DuplicateCopy({
    required this.id,
    required this.title,
    required this.artist,
    required this.format,
    required this.isLossless,
    required this.bitrate,
    required this.sampleRate,
    required this.added,
    required List<DuplicateFact> differences,
    required this.fileProblem,
  }) : differences = List.unmodifiable(differences);

  final String id;
  final String title;
  final String artist;

  /// 'FLAC', or 'Unknown'.
  final String format;

  /// Null for a codec of which that is not known.
  final bool? isLossless;

  /// '320 kbps'; null while it is not known.
  final String? bitrate;

  /// '44.1 kHz'; null while it is not known.
  final String? sampleRate;

  /// '3 Dec 2026'.
  final String added;

  /// The duration and the album, each only where the two copies differ in it.
  final List<DuplicateFact> differences;

  /// That its file on the server is missing or was not checked; null when it is
  /// there.
  final String? fileProblem;

  @override
  List<Object?> get fields => [
    id,
    title,
    artist,
    format,
    isLossless,
    bitrate,
    sampleRate,
    added,
    differences,
    fileProblem,
  ];
}

/// Something by which the two copies differ.
final class DuplicateFact extends ValueEqual {
  const DuplicateFact({required this.label, required this.value});

  /// 'Album'.
  final String label;

  final String value;

  @override
  List<Object?> get fields => [label, value];
}
