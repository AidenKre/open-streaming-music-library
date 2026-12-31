import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/downloads_usage.dart';

/// What the page Sync & storage shows. What is not known is left out.
final class SyncStorageState extends ValueEqual {
  SyncStorageState({
    required List<SyncPartState> parts,
    List<LabelledFacts> recentSyncs = const [],
    this.libraryProblem,
    this.usage,
    this.volumeBytes,
    this.serverName,
    this.largestAlbums,
  }) : parts = List.unmodifiable(parts),
       recentSyncs = List.unmodifiable(recentSyncs);

  final List<SyncPartState> parts;

  /// One for each job with a known last good end.
  final List<LabelledFacts> recentSyncs;

  /// Why the last sync of the library failed. Null when it did not.
  final String? libraryProblem;

  /// Null until it has been read.
  final DownloadsUsage? usage;

  /// The size of the volume with the downloads; null when it is not known.
  final int? volumeBytes;
  final String? serverName;

  /// Null without a download.
  final LargestAlbums? largestAlbums;

  /// This page with [parts] in place of its own.
  SyncStorageState withParts(List<SyncPartState> parts) => SyncStorageState(
    parts: parts,
    recentSyncs: recentSyncs,
    libraryProblem: libraryProblem,
    usage: usage,
    volumeBytes: volumeBytes,
    serverName: serverName,
    largestAlbums: largestAlbums,
  );

  @override
  List<Object?> get fields => [
    parts,
    recentSyncs,
    libraryProblem,
    usage,
    volumeBytes,
    serverName,
    largestAlbums,
  ];
}

/// The parts of the app that the page tells the state of, in display order.
enum SyncPart {
  history('History sync'),
  signIn('Sign-in storage'),
  uploads('Uploads'),
  cleanup('Storage cleanup');

  const SyncPart(this.title);

  final String title;
}

final class SyncPartState extends ValueEqual {
  SyncPartState(
    this.part, {
    List<String> summary = const [],
    this.details,
    this.isOpen = false,
  }) : summary = List.unmodifiable(summary);

  final SyncPart part;

  /// How it stands: 'Up to date', or several facts. Empty while that is not
  /// known.
  final List<String> summary;

  /// Null while there is nothing to open.
  final SyncPartDetails? details;

  /// Whether the [details] are shown.
  final bool isOpen;

  @override
  List<Object?> get fields => [part, summary, details, isOpen];
}

final class SyncPartDetails extends ValueEqual {
  SyncPartDetails({
    List<LabelledFacts> lines = const [],
    List<String> failures = const [],
    List<String> explanations = const [],
    List<ConflictState> conflicts = const [],
    this.offersRetry = false,
    this.retryOffReason,
  }) : lines = List.unmodifiable(lines),
       failures = List.unmodifiable(failures),
       explanations = List.unmodifiable(explanations),
       conflicts = List.unmodifiable(conflicts);

  final List<LabelledFacts> lines;

  /// What went wrong, each as a sentence.
  final List<String> failures;
  final List<String> explanations;
  final List<ConflictState> conflicts;
  final bool offersRetry;

  /// Why Retry cannot be pressed now. Null when it can.
  final String? retryOffReason;

  @override
  List<Object?> get fields => [
    lines,
    failures,
    explanations,
    conflicts,
    offersRetry,
    retryOffReason,
  ];
}

/// An event of the listening history that this device and the server have
/// differently.
final class ConflictState extends ValueEqual {
  const ConflictState({
    required this.eventUuid,
    required this.onThisDevice,
    required this.onServer,
  });

  final String eventUuid;
  final EventCopy onThisDevice;
  final EventCopy onServer;

  @override
  List<Object?> get fields => [eventUuid, onThisDevice, onServer];
}

/// One side's copy of an event.
final class EventCopy extends ValueEqual {
  EventCopy({
    required List<String> event,
    required this.occurredAt,
    required List<String> lengths,
  }) : event = List.unmodifiable(event),
       lengths = List.unmodifiable(lengths);

  /// What happened to what: 'play', 'track', 'Ember — Ann'.
  final List<String> event;
  final String occurredAt;

  /// How long it was played, and how long the track is.
  final List<String> lengths;

  @override
  List<Object?> get fields => [event, occurredAt, lengths];
}

/// What is known about [label]: 'Library' with '3 Dec 2026, 6:04 PM' and
/// '219 tracks'.
final class LabelledFacts extends ValueEqual {
  LabelledFacts(this.label, List<String> facts)
    : facts = List.unmodifiable(facts);

  final String label;
  final List<String> facts;

  @override
  List<Object?> get fields => [label, facts];
}

/// The albums that take the most room on this device.
final class LargestAlbums extends ValueEqual {
  LargestAlbums(List<LabelledFacts> albums, {required this.moreCount})
    : albums = List.unmodifiable(albums);

  /// The largest first.
  final List<LabelledFacts> albums;

  /// How many more albums have downloads.
  final int moreCount;

  @override
  List<Object?> get fields => [albums, moreCount];
}
