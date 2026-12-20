import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';

/// A place to go, as plain data. View models emit these through the effects
/// queue; only the shell turns one into a route.
///
/// No destination for Home or the annual recap, by design. Home is a root tab
/// of the shell that no view model opens. The recap page is gone and the Year
/// tab of Statistics replaces it: by the UI rework page catalogue (20, stats)
/// the page opens as `openStats()`, with no tab or year, and the tab is picked
/// on it, so [OpenStats] carries nothing.
@immutable
sealed class Destination {
  const Destination();

  /// What two destinations of one type are compared by.
  Object get _fields;

  @override
  bool operator ==(Object other) =>
      other is Destination &&
      other.runtimeType == runtimeType &&
      other._fields == _fields;

  @override
  int get hashCode => Object.hash(runtimeType, _fields);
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
  Object get _fields => (tab, downloadedOnly, pick);
}

final class OpenAlbum extends Destination {
  const OpenAlbum(this.album);

  final AlbumScope album;

  @override
  Object get _fields => album;
}

final class OpenArtist extends Destination {
  const OpenArtist(this.artist);

  final ArtistScope artist;

  @override
  Object get _fields => artist;
}

final class OpenRecentlyPlayed extends Destination {
  const OpenRecentlyPlayed();

  @override
  Object get _fields => ();
}

final class OpenRecentlyAdded extends Destination {
  const OpenRecentlyAdded();

  @override
  Object get _fields => ();
}

final class OpenSearch extends Destination {
  const OpenSearch();

  @override
  Object get _fields => ();
}

final class OpenSeeAll extends Destination {
  const OpenSeeAll(this.kind, {this.downloadedOnly = false});

  final SeeAllKind kind;

  /// Where the page's own Downloaded filter starts.
  final bool downloadedOnly;

  @override
  Object get _fields => (kind, downloadedOnly);
}

final class OpenGetInfo extends Destination {
  const OpenGetInfo(this.subject);

  final LibraryScope subject;

  @override
  Object get _fields => subject;
}

final class OpenEditConflict extends Destination {
  const OpenEditConflict();

  @override
  Object get _fields => ();
}

final class OpenPlayer extends Destination {
  const OpenPlayer();

  @override
  Object get _fields => ();
}

final class OpenQueue extends Destination {
  const OpenQueue();

  @override
  Object get _fields => ();
}

final class OpenSettings extends Destination {
  const OpenSettings();

  @override
  Object get _fields => ();
}

final class OpenSyncDiagnostics extends Destination {
  const OpenSyncDiagnostics();

  @override
  Object get _fields => ();
}

final class OpenIntegrations extends Destination {
  const OpenIntegrations();

  @override
  Object get _fields => ();
}

final class OpenUploads extends Destination {
  const OpenUploads();

  @override
  Object get _fields => ();
}

/// The files of one unpacked archive.
final class OpenUploadChildren extends Destination {
  const OpenUploadChildren({required this.batchUuid, required this.itemUuid});

  final String batchUuid;
  final String itemUuid;

  @override
  Object get _fields => (batchUuid, itemUuid);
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
  Object get _fields => (batchUuid, runId, startAt);

  @override
  bool operator ==(Object other) =>
      other is OpenUploadReview &&
      super == other &&
      listEquals(other.moreBatches, moreBatches);

  @override
  int get hashCode => Object.hash(super.hashCode, Object.hashAll(moreBatches));
}

final class OpenManageLibrary extends Destination {
  const OpenManageLibrary();

  @override
  Object get _fields => ();
}

final class OpenDeletionReview extends Destination {
  const OpenDeletionReview(this.request);

  final DeletionRequest request;

  @override
  Object get _fields => request;
}

/// The deletion history page: jobs and receipts.
final class OpenDeletionJobs extends Destination {
  const OpenDeletionJobs();

  @override
  Object get _fields => ();
}

final class OpenDuplicates extends Destination {
  const OpenDuplicates();

  @override
  Object get _fields => ();
}

final class OpenDownloads extends Destination {
  const OpenDownloads();

  @override
  Object get _fields => ();
}

final class OpenConversions extends Destination {
  const OpenConversions();

  @override
  Object get _fields => ();
}

final class OpenConvert extends Destination {
  const OpenConvert(this.scope);

  final LibraryScope scope;

  @override
  Object get _fields => scope;
}

final class OpenStats extends Destination {
  const OpenStats();

  @override
  Object get _fields => ();
}

final class OpenRanking extends Destination {
  const OpenRanking(this.kind);

  final RankingKind kind;

  @override
  Object get _fields => kind;
}

final class OpenChangeServer extends Destination {
  const OpenChangeServer();

  @override
  Object get _fields => ();
}

final class OpenItemMenu extends Destination {
  const OpenItemMenu(this.subject, this.anchor);

  final ItemMenuSubject subject;

  /// The row's global rectangle.
  final Rect anchor;

  @override
  Object get _fields => (subject, anchor);
}

/// A link that opens outside the app.
final class OpenExternalLink extends Destination {
  const OpenExternalLink(this.uri);

  final Uri uri;

  @override
  Object get _fields => uri;
}
