import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';

/// Every library action a surface offers on a [LibraryScope]: the
/// one controller behind TrackTile, LibraryCard and their pages' row taps.
///
/// Stateless and navigation-free (navigation is the view's, via
/// `library_routes.dart`; busy state belongs to the page controller that
/// shows it). Each method resolves membership through the model
/// (`BrowseRepository.getTracksForScope`, passing only whether streams are
/// unavailable now: offline, or the server check failed) and submits typed
/// requests to `PlaybackRequests.submit`, whose outcome it returns. Play and
/// Shuffle replace the queue with an album or artist; Play Next and Add to
/// Queue enqueue any scope.
abstract interface class LibraryActionControls {
  Future<PlaybackOutcome> playNext(LibraryScope scope);

  Future<PlaybackOutcome> addToQueue(LibraryScope scope);

  /// Replace the queue with an album or artist [collection], in its
  /// canonical order (shuffle off for the new session).
  Future<PlaybackOutcome> play(LibraryScope collection);

  /// Replace the queue with [collection] from a random member, followed by a
  /// random permutation of the rest.
  Future<PlaybackOutcome> shuffle(LibraryScope collection);

  /// Play an explicit ordered list (e.g. search results) from
  /// [startIndex].
  Future<PlaybackOutcome> playFromList(
    List<TrackUI> tracks,
    int startIndex, {
    required String source,
  });

  /// A browse row tap: play [album]'s list (or, null, the library's) from
  /// [track], in the list's [CollectionOrdering], keeping the list's
  /// [downloadedOnly] filter so the queue is what the list shows.
  Future<PlaybackOutcome> playQuery(
    TrackUI track, {
    AlbumScope? album,
    required bool downloadedOnly,
  });

  /// Download the scope's missing tracks at the default download quality.
  Future<void> download(LibraryScope scope);

  Future<void> downloadAtQuality(LibraryScope scope, String quality);

  /// Delete the scope's local downloads (never anything on the server).
  Future<void> deleteDownloads(LibraryScope scope);
}

final libraryActionsProvider = Provider<LibraryActionControls>(
  LibraryActions.new,
);

class LibraryActions implements LibraryActionControls {
  LibraryActions(this._ref);

  final Ref _ref;

  Never _unimplemented() => throw UnimplementedError('LibraryActions $_ref');

  @override
  Future<PlaybackOutcome> playNext(LibraryScope scope) => _unimplemented();

  @override
  Future<PlaybackOutcome> addToQueue(LibraryScope scope) => _unimplemented();

  @override
  Future<PlaybackOutcome> play(LibraryScope collection) => _unimplemented();

  @override
  Future<PlaybackOutcome> shuffle(LibraryScope collection) => _unimplemented();

  @override
  Future<PlaybackOutcome> playFromList(
    List<TrackUI> tracks,
    int startIndex, {
    required String source,
  }) => _unimplemented();

  @override
  Future<PlaybackOutcome> playQuery(
    TrackUI track, {
    AlbumScope? album,
    required bool downloadedOnly,
  }) => _unimplemented();

  @override
  Future<void> download(LibraryScope scope) => _unimplemented();

  @override
  Future<void> downloadAtQuality(LibraryScope scope, String quality) =>
      _unimplemented();

  @override
  Future<void> deleteDownloads(LibraryScope scope) => _unimplemented();
}

/// The queue source of a track tapped in the recents surfaces.
const recentsQueueSource = 'recents';

extension RecentTrackPlay on LibraryActionControls {
  /// A recent track tap: a new single-track queue and one track click.
  Future<PlaybackOutcome> playRecentTrack(TrackUI track) =>
      throw UnimplementedError();
}

/// The queue source of a track tapped on the statistics screens.
const listeningStatsQueueSource = 'listening_stats';

extension StatsTrackPlay on LibraryActionControls {
  /// A statistics track tap: a new single-track queue and one track click.
  Future<PlaybackOutcome> playStatsTrack(TrackUI track) =>
      throw UnimplementedError();
}

/// Shown when nothing in a collection plays on this device offline (the
/// collection header's disabled note and the menu actions' message).
const nothingPlaysOfflineMessage = 'Nothing here plays offline.';

/// The one outcome to user-facing text mapping for playback requests; null
/// when there is nothing to say.
String? playbackOutcomeMessage(PlaybackOutcome outcome) =>
    throw UnimplementedError();

/// Shown when a library menu's Download did not go through. It
/// fails only on a local fault of unknown cause, which a retry is not known
/// to fix, so no "Try again."
String downloadFailedMessage(LibraryScope scope) => throw UnimplementedError();

/// Shown when no re-download could be queued: a damaged or out-of-date
/// download's re-download, or the library menu's damaged re-download.
const redownloadFailedMessage = "Couldn't queue re-download.";

/// The message after a damaged or out-of-date re-download: null when every
/// track was queued, [redownloadFailedMessage] when none was, else how many
/// of them could not be.
String? redownloadResultMessage(({int failed, int total}) r) =>
    throw UnimplementedError();

/// Shown when a library menu's Delete download(s) did not finish.
String deleteDownloadsFailedMessage(LibraryScope scope) =>
    throw UnimplementedError();

/// Awaits a library menu's Download or Delete: null when it went through
/// (downloads show their progress elsewhere), else [failure].
Future<String?> downloadActionMessage(
  Future<void> Function() action,
  String failure,
) => throw UnimplementedError();
