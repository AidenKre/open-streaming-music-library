import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/session/session_host.dart';

/// How the old pages open another page: each function names a destination.
///
/// Its page goes on the shown tab, through the shared navigation. For a caller
/// that itself lies above the frame it is put on top of that caller instead.

/// An artist's album grid.
void openArtistDetail(BuildContext context, ArtistUI artist) =>
    _open(context, OpenArtist(ArtistScope(artistId: artist.id)));

/// An album's track list.
void openAlbumDetail(BuildContext context, AlbumUI album) => _open(
  context,
  OpenAlbum(AlbumScope(artistId: album.artistId, albumId: album.id)),
);

/// The Get info inspector for [track].
void openTrackInfo(BuildContext context, TrackUI track) =>
    _open(context, OpenGetInfo(TrackScope(track)));

/// Home's entry-point destinations.
enum BrowseDestination { artists, albums, tracks, downloaded, listeningStats }

/// Asks for the page of [destination] through the effects queue, whoever calls:
/// the lists belong to the Library tab, which only the switch knows.
void openBrowse(BuildContext context, BrowseDestination destination) =>
    askForDestination(context, switch (destination) {
      BrowseDestination.artists => const OpenLibrary(),
      BrowseDestination.albums => const OpenLibrary(tab: MediaKind.albums),
      BrowseDestination.tracks => const OpenLibrary(tab: MediaKind.tracks),
      BrowseDestination.downloaded => const OpenLibrary(downloadedOnly: true),
      BrowseDestination.listeningStats => const OpenStats(),
    });

/// See all recently played, starting from [initialDownloaded] (Home's chip
/// value). Each push is a fresh snapshot.
void openSeeAllRecents(
  BuildContext context, {
  required bool initialDownloaded,
}) => _open(context, OpenRecentlyPlayed(downloadedOnly: initialDownloaded));

void _open(BuildContext context, Destination destination) {
  if (SessionHost.openOnTop(context, destination)) return;
  ProviderScope.containerOf(
    context,
    listen: false,
  ).read(navigationCommandsProvider).open(destination);
}
