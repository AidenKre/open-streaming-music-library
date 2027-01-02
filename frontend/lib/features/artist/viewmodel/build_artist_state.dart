import 'package:frontend/features/artist/viewmodel/artist_reading.dart';
import 'package:frontend/features/artist/viewmodel/artist_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:riverpod/riverpod.dart';

/// The state of an artist's page from what the model says ([reading]).
/// [isBusy] is whether anything is being started.
ArtistState buildArtistState(ArtistReading reading, {required bool isBusy}) {
  final artist = reading.artist.value;
  return ArtistState(
    status: _status(reading),
    tabName: reading.tabName,
    syncLine: reading.syncLine,
    header: artist == null
        ? null
        : ArtistHeader(
            name: artist.name,
            coverArtId: artist.coverArtId,
            facts: reading.facts,
          ),
    content: _content(reading),
    isOffline: reading.isOffline,
    alwaysShowsRowMenu: reading.alwaysShowsRowMenu,
    canPlay: artist != null && reading.canPlay,
    playOffReason: artist == null ? null : reading.playOffReason,
    isPlaybackOn: reading.isPlaybackOn,
    isBusy: isBusy,
  );
}

LoadStatus _status(ArtistReading reading) {
  if (reading.isGone) return const EmptyStatus(message: artistGoneMessage);
  final artist = reading.artist;
  final lists = [for (final list in reading.lists.values) list.rows];
  if (artist.hasOnlyFailed || lists.any((rows) => rows.failedEmpty)) {
    return const ErrorStatus(message: artistLoadFailedMessage, canRetry: true);
  }
  return artist.hasValue && lists.every((rows) => rows.hasFirstRows)
      ? const ReadyStatus()
      : const LoadingStatus();
}

ArtistContent _content(ArtistReading reading) {
  if (reading.isGone) {
    return ArtistOverview(
      albums: const [],
      singles: const [],
      tracks: const [],
    );
  }
  if (reading.open case (:final section, :final sort)) {
    return ArtistFullList(
      section: section,
      sort: sort,
      rows: switch (section) {
        ArtistSection.albums => _albumRows(reading),
        ArtistSection.singles ||
        ArtistSection.tracks => _trackRows(reading, section),
      },
      moreStatus: reading.lists[section]!.rows.moreStatus(
        failure: artistRowsFailedMessage,
      ),
    );
  }
  return ArtistOverview(
    albums: _albumRows(reading),
    singles: _trackRows(reading, ArtistSection.singles),
    tracks: _trackRows(reading, ArtistSection.tracks),
  );
}

List<LibraryAlbumRow> _albumRows(ArtistReading reading) => [
  for (final item in reading.lists[ArtistSection.albums]!.rows.items)
    if (item case AlbumItem(:final id, :final album))
      libraryAlbumRowOf(album, reading.albums[id]!),
];

List<LibraryTrackRow> _trackRows(
  ArtistReading reading,
  ArtistSection section,
) => [
  for (final item in reading.lists[section]!.rows.items)
    if (item case TrackItem(:final id, :final track))
      libraryTrackRowOf(track, reading.tracks[id]!),
];
