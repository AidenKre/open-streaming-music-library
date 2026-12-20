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
}

final class OpenAlbum extends Destination {
  const OpenAlbum(this.album);

  final AlbumScope album;
}

final class OpenArtist extends Destination {
  const OpenArtist(this.artist);

  final ArtistScope artist;
}

final class OpenRecentlyPlayed extends Destination {
  const OpenRecentlyPlayed();
}

final class OpenRecentlyAdded extends Destination {
  const OpenRecentlyAdded();
}

final class OpenSearch extends Destination {
  const OpenSearch();
}

final class OpenSeeAll extends Destination {
  const OpenSeeAll(this.kind, {this.downloadedOnly = false});

  final SeeAllKind kind;

  /// Where the page's own Downloaded filter starts.
  final bool downloadedOnly;
}

final class OpenGetInfo extends Destination {
  const OpenGetInfo(this.subject);

  final LibraryScope subject;
}

final class OpenEditConflict extends Destination {
  const OpenEditConflict();
}

final class OpenPlayer extends Destination {
  const OpenPlayer();
}

final class OpenQueue extends Destination {
  const OpenQueue();
}

final class OpenSettings extends Destination {
  const OpenSettings();
}

final class OpenSyncDiagnostics extends Destination {
  const OpenSyncDiagnostics();
}

final class OpenIntegrations extends Destination {
  const OpenIntegrations();
}

final class OpenUploads extends Destination {
  const OpenUploads();
}

/// The files of one unpacked archive.
final class OpenUploadChildren extends Destination {
  const OpenUploadChildren({required this.batchUuid, required this.itemUuid});

  final String batchUuid;
  final String itemUuid;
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
}

final class OpenManageLibrary extends Destination {
  const OpenManageLibrary();
}

final class OpenDeletionReview extends Destination {
  const OpenDeletionReview(this.request);

  final DeletionRequest request;
}

final class OpenDuplicates extends Destination {
  const OpenDuplicates();
}

final class OpenDownloads extends Destination {
  const OpenDownloads();
}

final class OpenConversions extends Destination {
  const OpenConversions();
}

final class OpenConvert extends Destination {
  const OpenConvert(this.scope);

  final LibraryScope scope;
}

final class OpenStats extends Destination {
  const OpenStats();
}

final class OpenRanking extends Destination {
  const OpenRanking(this.kind);

  final RankingKind kind;
}

final class OpenChangeServer extends Destination {
  const OpenChangeServer();
}

final class OpenItemMenu extends Destination {
  const OpenItemMenu(this.subject, this.anchor);

  final ItemMenuSubject subject;

  /// The row's global rectangle.
  final Rect anchor;
}

/// A link that opens outside the app.
final class OpenExternalLink extends Destination {
  const OpenExternalLink(this.uri);

  final Uri uri;
}
