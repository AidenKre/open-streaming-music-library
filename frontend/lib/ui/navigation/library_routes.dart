import 'dart:async';

import 'package:flutter/material.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// How the old pages open another page: each function names a destination,
/// whose page is pushed on the caller's navigator.

/// An artist's album grid.
void openArtistDetail(BuildContext context, ArtistUI artist) =>
    _push(context, OpenArtist(ArtistScope(artistId: artist.id)));

/// An album's track list.
void openAlbumDetail(BuildContext context, AlbumUI album) => _push(
  context,
  OpenAlbum(AlbumScope(artistId: album.artistId, albumId: album.id)),
);

/// The Get info inspector for [track].
void openTrackInfo(BuildContext context, TrackUI track) =>
    _push(context, OpenGetInfo(TrackScope(track)));

/// Home's entry-point destinations, opened on Home's navigator.
enum BrowseDestination { artists, albums, tracks, downloaded, listeningStats }

/// Opens a browse-all page; each owns one back AppBar.
void openBrowse(BuildContext context, BrowseDestination destination) =>
    _push(context, switch (destination) {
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
}) => _push(context, OpenRecentlyPlayed(downloadedOnly: initialDownloaded));

void _push(BuildContext context, Destination destination) {
  final page = pageToPush(context, destination);
  unawaited(
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page)),
  );
}
