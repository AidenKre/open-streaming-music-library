import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';

/// A place to go, as plain data. View models emit these through the effects
/// queue; only the shell turns one into a route. Every subclass is value-equal.
@immutable
sealed class Destination {
  const Destination();
}

final class OpenLibrary extends Destination {
  const OpenLibrary({
    this.tab = LibraryTab.artists,
    this.downloadedOnly = false,
    this.pick,
  });

  final LibraryTab tab;
  final bool downloadedOnly;

  /// Null: not pick mode.
  final PickPurpose? pick;

  @override
  bool operator ==(Object other) =>
      other is OpenLibrary &&
      other.tab == tab &&
      other.downloadedOnly == downloadedOnly &&
      other.pick == pick;

  @override
  int get hashCode => Object.hash(OpenLibrary, tab, downloadedOnly, pick);
}

final class OpenAlbum extends Destination {
  const OpenAlbum(this.album);

  final AlbumScope album;

  @override
  bool operator ==(Object other) => other is OpenAlbum && other.album == album;

  @override
  int get hashCode => Object.hash(OpenAlbum, album);
}

final class OpenArtist extends Destination {
  const OpenArtist(this.artist);

  final ArtistScope artist;

  @override
  bool operator ==(Object other) =>
      other is OpenArtist && other.artist == artist;

  @override
  int get hashCode => Object.hash(OpenArtist, artist);
}

final class OpenRecentlyPlayed extends Destination {
  const OpenRecentlyPlayed();

  @override
  bool operator ==(Object other) => other is OpenRecentlyPlayed;

  @override
  int get hashCode => (OpenRecentlyPlayed).hashCode;
}

final class OpenRecentlyAdded extends Destination {
  const OpenRecentlyAdded();

  @override
  bool operator ==(Object other) => other is OpenRecentlyAdded;

  @override
  int get hashCode => (OpenRecentlyAdded).hashCode;
}

final class OpenSearch extends Destination {
  const OpenSearch();

  @override
  bool operator ==(Object other) => other is OpenSearch;

  @override
  int get hashCode => (OpenSearch).hashCode;
}

final class OpenSeeAll extends Destination {
  const OpenSeeAll(this.kind, {this.downloadedOnly = false});

  final SeeAllKind kind;

  /// Where the page's own Downloaded filter starts.
  final bool downloadedOnly;

  @override
  bool operator ==(Object other) =>
      other is OpenSeeAll &&
      other.kind == kind &&
      other.downloadedOnly == downloadedOnly;

  @override
  int get hashCode => Object.hash(OpenSeeAll, kind, downloadedOnly);
}

final class OpenGetInfo extends Destination {
  const OpenGetInfo(this.subject);

  final LibraryScope subject;

  @override
  bool operator ==(Object other) =>
      other is OpenGetInfo && other.subject == subject;

  @override
  int get hashCode => Object.hash(OpenGetInfo, subject);
}

final class OpenEditConflict extends Destination {
  const OpenEditConflict();

  @override
  bool operator ==(Object other) => other is OpenEditConflict;

  @override
  int get hashCode => (OpenEditConflict).hashCode;
}

final class OpenPlayer extends Destination {
  const OpenPlayer();

  @override
  bool operator ==(Object other) => other is OpenPlayer;

  @override
  int get hashCode => (OpenPlayer).hashCode;
}

final class OpenQueue extends Destination {
  const OpenQueue();

  @override
  bool operator ==(Object other) => other is OpenQueue;

  @override
  int get hashCode => (OpenQueue).hashCode;
}

final class OpenSettings extends Destination {
  const OpenSettings();

  @override
  bool operator ==(Object other) => other is OpenSettings;

  @override
  int get hashCode => (OpenSettings).hashCode;
}

final class OpenSyncDiagnostics extends Destination {
  const OpenSyncDiagnostics();

  @override
  bool operator ==(Object other) => other is OpenSyncDiagnostics;

  @override
  int get hashCode => (OpenSyncDiagnostics).hashCode;
}

final class OpenIntegrations extends Destination {
  const OpenIntegrations();

  @override
  bool operator ==(Object other) => other is OpenIntegrations;

  @override
  int get hashCode => (OpenIntegrations).hashCode;
}

final class OpenUploads extends Destination {
  const OpenUploads();

  @override
  bool operator ==(Object other) => other is OpenUploads;

  @override
  int get hashCode => (OpenUploads).hashCode;
}

/// The files of one unpacked archive.
final class OpenUploadChildren extends Destination {
  const OpenUploadChildren({required this.batchUuid, required this.itemUuid});

  final String batchUuid;
  final String itemUuid;

  @override
  bool operator ==(Object other) =>
      other is OpenUploadChildren &&
      other.batchUuid == batchUuid &&
      other.itemUuid == itemUuid;

  @override
  int get hashCode => Object.hash(OpenUploadChildren, batchUuid, itemUuid);
}

final class OpenUploadReview extends Destination {
  const OpenUploadReview({
    required this.batchUuid,
    this.runId,
    this.startAt,
    this.moreBatches = const [],
  });

  final String batchUuid;

  /// Null: the batch belongs to no upload run.
  final String? runId;

  /// The item to start at; null: the first that needs review.
  final String? startAt;

  /// Batches to review after [batchUuid], in order.
  final List<String> moreBatches;

  @override
  bool operator ==(Object other) =>
      other is OpenUploadReview &&
      other.batchUuid == batchUuid &&
      other.runId == runId &&
      other.startAt == startAt &&
      listEquals(other.moreBatches, moreBatches);

  @override
  int get hashCode => Object.hash(
    OpenUploadReview,
    batchUuid,
    runId,
    startAt,
    Object.hashAll(moreBatches),
  );
}

final class OpenManageLibrary extends Destination {
  const OpenManageLibrary();

  @override
  bool operator ==(Object other) => other is OpenManageLibrary;

  @override
  int get hashCode => (OpenManageLibrary).hashCode;
}

final class OpenDeletionReview extends Destination {
  const OpenDeletionReview(this.request);

  final DeletionRequest request;

  @override
  bool operator ==(Object other) =>
      other is OpenDeletionReview && other.request == request;

  @override
  int get hashCode => Object.hash(OpenDeletionReview, request);
}

final class OpenDuplicates extends Destination {
  const OpenDuplicates();

  @override
  bool operator ==(Object other) => other is OpenDuplicates;

  @override
  int get hashCode => (OpenDuplicates).hashCode;
}

final class OpenDownloads extends Destination {
  const OpenDownloads();

  @override
  bool operator ==(Object other) => other is OpenDownloads;

  @override
  int get hashCode => (OpenDownloads).hashCode;
}

final class OpenConversions extends Destination {
  const OpenConversions();

  @override
  bool operator ==(Object other) => other is OpenConversions;

  @override
  int get hashCode => (OpenConversions).hashCode;
}

final class OpenConvert extends Destination {
  const OpenConvert(this.scope);

  final LibraryScope scope;

  @override
  bool operator ==(Object other) =>
      other is OpenConvert && other.scope == scope;

  @override
  int get hashCode => Object.hash(OpenConvert, scope);
}

final class OpenStats extends Destination {
  const OpenStats();

  @override
  bool operator ==(Object other) => other is OpenStats;

  @override
  int get hashCode => (OpenStats).hashCode;
}

final class OpenRanking extends Destination {
  const OpenRanking(this.kind);

  final RankingKind kind;

  @override
  bool operator ==(Object other) => other is OpenRanking && other.kind == kind;

  @override
  int get hashCode => Object.hash(OpenRanking, kind);
}

final class OpenChangeServer extends Destination {
  const OpenChangeServer();

  @override
  bool operator ==(Object other) => other is OpenChangeServer;

  @override
  int get hashCode => (OpenChangeServer).hashCode;
}

final class OpenItemMenu extends Destination {
  const OpenItemMenu(this.subject, this.anchor);

  final ItemMenuSubject subject;

  /// The row's global rectangle.
  final Rect anchor;

  @override
  bool operator ==(Object other) =>
      other is OpenItemMenu &&
      other.subject == subject &&
      other.anchor == anchor;

  @override
  int get hashCode => Object.hash(OpenItemMenu, subject, anchor);
}

/// A link that opens outside the app.
final class OpenExternalLink extends Destination {
  const OpenExternalLink(this.uri);

  final Uri uri;

  @override
  bool operator ==(Object other) =>
      other is OpenExternalLink && other.uri == uri;

  @override
  int get hashCode => Object.hash(OpenExternalLink, uri);
}
