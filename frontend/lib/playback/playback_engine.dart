import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// Where an item plays from: its local download or the server's stream.
enum PlaybackSourceKind { local, remote }

/// What the engine is doing (processing axis), independent of the
/// desired transport ([EngineTransportState.playing]).
enum EngineProcessingState { idle, loading, buffering, ready, completed }

/// Native looping over the loaded window. The model owns logical end and
/// wrap; the core asks for [all] only when the window holds the whole queue.
enum EngineLoopMode { off, all, one }

/// Desired transport as the engine reports it plus its processing state.
class EngineTransportState extends ValueEqual {
  const EngineTransportState(this.playing, this.processingState);
  final bool playing;
  final EngineProcessingState processingState;

  @override
  List<Object?> get fields => [playing, processingState];

  @override
  String toString() => 'EngineTransportState($playing, $processingState)';
}

/// The engine advanced onto an entry that cannot play offline; the core
/// decides where playback goes instead.
class UnavailableAdvance {
  final int itemId;
  final int playPosition;

  const UnavailableAdvance({required this.itemId, required this.playPosition});
}

/// Why playback moved. Commands carry it in-band; the engine
/// infers [naturalAdvance] and [repeatOneRestart] from the plugin.
enum PlaybackTransitionCause {
  userSeek,
  userSkip,
  queueReplacement,
  queueEdit,
  reconcileContinuation,
  qualityRebuild,
  sourceRefresh,
  naturalAdvance,
  repeatOneRestart,
  stop,
}

/// Whether the file of a track with the version [streamed] came before the one
/// with [now]. Not when one of the two is unknown.
bool isOlderFile(int? streamed, int? now) =>
    streamed != null && now != null && streamed < now;

/// Immutable identity of one created engine source, captured when the
/// source was built. [sourceId] is unique per created source.
class EngineSourceIdentity extends ValueEqual {
  const EngineSourceIdentity({
    required this.sourceId,
    required this.sessionId,
    required this.itemId,
    required this.trackUuid,
    this.localPath,
    this.fileVersion,
  });
  final int sourceId;
  final int? sessionId;
  final int itemId;
  final String trackUuid;

  /// The local file this source plays, or null for a stream. Fixed for the
  /// source's life. A failure is classified by what the failing source actually
  /// loaded, not by the catalog's current path.
  final String? localPath;

  /// The version of the server's file that a stream was built for; null for a
  /// local file, or when it was unknown.
  final int? fileVersion;

  /// Whether this streams an older file than the one with [version].
  bool streamsFileBefore(int? version) => isOlderFile(fileVersion, version);

  /// The source kind the engine applied when it built this source: [localPath]
  /// is set iff the engine applied `local`.
  PlaybackSourceKind get sourceKind =>
      localPath != null ? PlaybackSourceKind.local : PlaybackSourceKind.remote;

  @override
  List<Object?> get fields => [
    sourceId,
    sessionId,
    itemId,
    trackUuid,
    localPath,
    fileVersion,
  ];

  @override
  String toString() =>
      'EngineSourceIdentity(#$sourceId, session $sessionId, item $itemId)';
}

/// One ordered engine observation with provenance.
/// Identity is captured when the observation is made, never reconstructed
/// later. While a structural change or seek is being applied the plugin's
/// index may refer to the old playlist: such observations are [uncertain]
/// and carry the last settled identity; consumers must not credit or
/// attribute them. A settled observation follows each applied change.
class PlaybackObservation {
  const PlaybackObservation({
    required this.runtimeId,
    required this.sequence,
    required this.playlistRevision,
    required this.source,
    required this.position,
    required this.duration,
    required this.playing,
    required this.processingState,
    required this.transitionCause,
    required this.rate,
    required this.uncertain,
  });
  final int runtimeId;
  final int sequence;
  final int playlistRevision;
  final EngineSourceIdentity? source;
  final Duration position;

  /// Engine-measured duration; null = unknown (never zero).
  final Duration? duration;
  final bool playing;
  final EngineProcessingState processingState;
  final PlaybackTransitionCause? transitionCause;

  /// Reserved for a future speed setting.
  final double rate;
  final bool uncertain;

  @override
  String toString() =>
      'PlaybackObservation(#$sequence rev $playlistRevision '
      '$source ${uncertain ? 'uncertain ' : ''}$transitionCause)';
}

/// How an issued load ended. [superseded]: a later seed replaced it.
/// [interrupted]: a stop cut it short; the playlist stays seeded.
enum EngineLoadOutcome { loaded, failed, superseded, interrupted }

/// Completion of a load the engine issued for playlist [playlistRevision].
/// Loads are never awaited by the playback lane.
class EngineLoadEvent {
  const EngineLoadEvent({
    required this.playlistRevision,
    required this.outcome,
    this.duration,
    this.errorCode,
    this.errorMessage,
    this.source,
  });
  final int playlistRevision;
  final EngineLoadOutcome outcome;

  /// The seed's current source: what the load was about.
  final EngineSourceIdentity? source;

  /// Engine-measured duration of the current source; null = unknown.
  final Duration? duration;

  /// Raw plugin error (no HTTP status; classification is the core's job).
  final int? errorCode;
  final String? errorMessage;
}

/// The load of a seed failed. A load that a newer seed replaced, or that a stop
/// ended, is no failure. Loads are never awaited by the playback lane.
class EngineLoadFailure {
  const EngineLoadFailure({
    required this.seedRevision,
    required this.source,
    this.errorCode,
  });

  /// The playlist revision of the seed.
  final int seedRevision;

  /// The current source of the seed.
  final EngineSourceIdentity source;

  /// The plugin's own code (no HTTP status: classification is the core's job).
  final int? errorCode;
}

/// A raw plugin failure for one source (no HTTP status: classification is
/// the core's job). [source] is the failing source's identity, mapped through
/// what the plugin has applied; while a transition is pending the plugin's
/// index may name the old playlist, so the failure is [uncertain] with no
/// source.
class EngineSourceFailure {
  const EngineSourceFailure({
    required this.playlistRevision,
    required this.source,
    required this.uncertain,
    this.errorCode,
    this.errorMessage,
  });
  final int playlistRevision;
  final EngineSourceIdentity? source;
  final bool uncertain;
  final int? errorCode;
  final String? errorMessage;
}

/// A native command the engine issues to the plugin.
/// There is no move: reorders are a remove plus an insert.
enum EngineCommand {
  play,
  pause,
  seek,
  insert,
  remove,
  setLoopMode,
  setVolume,
  stop,
}

/// Why a native command did not take effect.
enum EngineCommandFailureReason {
  /// The plugin threw.
  failed,

  /// The plugin accepted the call but did not apply it (a seek while the
  /// plugin is loading returns without seeking).
  dropped,

  /// The plugin reported an index the applied playlist cannot explain (a
  /// late or stale index report); it is never committed.
  unexplainedIndex,
}

/// What a failed command was about, by identity only: never a URL, a token
/// or a file path.
class EngineCommandTarget extends ValueEqual {
  const EngineCommandTarget({
    required this.itemId,
    required this.trackUuid,
    required this.sourceKind,
  });
  final int itemId;
  final String trackUuid;
  final PlaybackSourceKind sourceKind;

  @override
  List<Object?> get fields => [itemId, trackUuid, sourceKind];

  @override
  String toString() => 'EngineCommandTarget(item $itemId, $sourceKind)';
}

/// A typed native command failure on the engine's stream.
/// When [diverged] the native playlist or output can no longer be trusted:
/// the engine reports nothing as settled until the next seed, and the
/// playback core rebuilds from queue data. Carries no plugin message (it
/// can quote a stream URL or a file path).
class EngineCommandFailure {
  const EngineCommandFailure({
    required this.runtimeId,
    required this.seedRevision,
    required this.playlistRevision,
    required this.command,
    required this.reason,
    required this.diverged,
    this.target,
    this.position,
    this.cause,
    this.errorCode,
  });
  final int runtimeId;

  /// The playlist revision of the seed whose playlist the command acted on.
  final int seedRevision;
  final int playlistRevision;

  /// Null only for an [EngineCommandFailureReason.unexplainedIndex] outside
  /// any command.
  final EngineCommand? command;
  final EngineCommandFailureReason reason;
  final bool diverged;
  final EngineCommandTarget? target;

  /// The position a seek asked for.
  final Duration? position;

  /// The transition the command carried (a seek's cause).
  final PlaybackTransitionCause? cause;
  final int? errorCode;

  @override
  String toString() =>
      'EngineCommandFailure($command $reason, $target, '
      'seed $seedRevision${diverged ? ', diverged' : ''})';
}

/// The playback engine seen by the playback core. No plugin types
/// cross this boundary; `JustAudioEngine` is the only adapter.
///
/// Commands return once issued: the engine orders native work itself and
/// reports slow completion (loads) as events, so a stalled load never blocks
/// the caller. Pause, stop and volume reach the plugin immediately, never
/// behind queued native work.
abstract interface class PlaybackEngine {
  /// Replaces the loaded window with [entries], current item first to play.
  /// Sources built from now on belong to [sessionId]. [currentSourceKind] is
  /// the resolver's verdict for the current item, applied as given; null
  /// keeps the rule's plan.
  Future<void> setSeed(
    List<QueuePlaybackEntry> entries, {
    required int currentItemId,
    int? sessionId,
    PlaybackTransitionCause cause = PlaybackTransitionCause.queueReplacement,
    Duration initialPosition = Duration.zero,
    bool autoPlay = false,
    bool shuffleEnabled = false,
    PlaybackSourceKind? currentSourceKind,
  });

  /// Inserts entries not yet loaded at their play positions.
  Future<void> addEntries(List<QueuePlaybackEntry> entries);

  /// Replaces everything after the current item with [entries].
  Future<void> replaceFutureEntries({
    required int currentItemId,
    required List<QueuePlaybackEntry> entries,
  });

  /// Rebuilds the window around the (kept) current item.
  Future<void> rebuildAroundCurrent({
    required int currentItemId,
    required List<QueuePlaybackEntry> entries,
  });

  Future<void> removeItem(int itemId);

  /// Updates loaded entries' metadata without rebuilding sources.
  void replaceLoadedEntriesMetadata(List<QueuePlaybackEntry> updatedEntries);

  /// Rebuilds sources whose local-file vs. stream availability changed, and
  /// streams of a file the server has replaced, except the current one.
  Future<void> refreshLoadedSourcesForAvailabilityChanges(
    List<QueuePlaybackEntry> updatedEntries,
  );

  /// Stream quality applied to sources built from now on.
  void setStreamQuality(String quality);
  Future<void> rebuildCurrentSource(String quality, Duration seekTo);
  Future<void> rebuildAllSources(String quality, Duration seekTo);

  Future<void> seekToItem(
    int itemId, {
    Duration position = Duration.zero,
    PlaybackTransitionCause cause = PlaybackTransitionCause.userSkip,
  });
  Future<void> play();
  Future<void> pause();

  /// A user seek within the current item.
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> stop();
  Future<void> setLoopMode(EngineLoopMode mode);

  int? get currentItemId;

  /// The source kind applied to the loaded source of [itemId], or null when
  /// it is not loaded.
  PlaybackSourceKind? sourceKindOf(int itemId);

  /// Whether the loaded source of [stored] streams a file that the server has
  /// replaced since, by what [stored] says.
  bool streamsOldFileOf(QueuePlaybackEntry stored);

  /// Bumped by every structural playlist change the engine issues.
  int get playlistRevision;
  Duration get position;
  int get queueLength;
  List<int> get loadedItemIds;
  bool hasItem(int itemId);

  Stream<EngineTransportState> get transportStateStream;
  Stream<Duration> get positionStream;
  Stream<int?> get currentItemIdStream;
  Stream<UnavailableAdvance> get unavailableAdvanceStream;
  Stream<EngineLoadEvent> get loadEvents;
  Stream<EngineLoadFailure> get loadFailures;
  Stream<EngineSourceFailure> get sourceFailures;

  /// Typed native command failures.
  Stream<EngineCommandFailure> get commandFailures;

  /// Completes once every native command issued so far has been applied:
  /// true if all applied, false if one failed or a newer seed replaced
  /// them (coverage is acknowledged at native application).
  /// Never awaited inside the playback lane (a stalled load would hold it).
  Future<bool> whenApplied();

  /// Identifies this engine instance in its observations.
  int get runtimeId;
  Stream<PlaybackObservation> get observations;

  /// The sound of the current item as last settled; null before the first one
  /// and with an empty playlist.
  PlayingSound? get playingSound;

  /// Each change of [playingSound].
  Stream<PlayingSound?> get playingSounds;

  void dispose();
}
