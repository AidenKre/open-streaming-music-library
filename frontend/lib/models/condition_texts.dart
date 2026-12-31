import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/server_blocked_reason.dart';

/// Deliberately names all three kinds of server-side change: staleness is
/// revision-derived, so a tag or artwork edit made elsewhere flags a download
/// just like a master conversion does.
String staleDownloadsBannerLabel(int count) =>
    '${countText(count, '1 downloaded track', 'downloaded tracks')} '
    'changed on the server '
    'since you downloaded ${count == 1 ? 'it' : 'them'} '
    '(audio, tags, or artwork).';

/// What a person reads about a blocked session; null when it is not blocked.
({String title, String detail})? serverBlockedTexts(
  ServerBlockedReason reason,
) => switch (reason) {
  ServerBlockedReason.none => null,
  ServerBlockedReason.signedOut => (
    title: 'Signed out',
    detail: 'Sign in again to resume network features.',
  ),
  ServerBlockedReason.differentServer => (
    title: 'Different server',
    detail:
        'This library belongs to another server. Network features are paused.',
  ),
};

/// Shown when the library on this device could not be read and there is nothing
/// of it to show.
const libraryLoadFailedMessage = "Couldn't load your library.";

/// Shown while this device has no tracks and no complete library sync has ended
/// on it: the library may well have some.
const libraryNotSyncedMessage =
    'Your library has not synced to this device yet.';

/// Shown in place of what was played until syncs have brought the listening
/// history and the library to this device: there may well have been listens.
const historyNeverSyncedMessage =
    'Your listening history has not synced to this device yet.';

/// Shown when the listens of this device and the server could not be exchanged.
const historyNotSyncedMessage = "Couldn't sync your listening history.";

/// Shown after the rows of a library list when the last read failed.
const libraryRowsFailedMessage = "Couldn't load more of your library.";

/// Shown when a library that has music has none of [kind], or of any kind when
/// that is null; with [downloadedOnly] none that is on this device.
String emptyListMessage(MediaKind? kind, {required bool downloadedOnly}) {
  final what = switch (kind) {
    null => 'music',
    MediaKind.artists => 'artists',
    MediaKind.albums => 'albums',
    MediaKind.singles => 'singles',
    MediaKind.tracks => 'tracks',
  };
  return downloadedOnly ? 'No downloaded $what' : 'No $what yet';
}

/// Shown when nothing in the library matches [searchText].
String noResultsMessage(String searchText) => 'No results for “$searchText”.';

/// Marks a track in a codec this device cannot decode.
const unsupportedCodecLabel = 'Unsupported codec';

/// Explains [unsupportedCodecLabel] for [codec], named as a person reads it.
String unsupportedCodecExplanation(String codec) =>
    'This device can’t play $codec. Online it streams transcoded; offline it '
    'is skipped.';
