import 'dart:ui' show Rect;

import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';

/// A place to go, as plain data. View models emit these through the effects
/// queue; only the shell turns one into a route.
///
/// Home has none: it is a root tab of the shell that no view model opens.
sealed class Destination extends ValueEqual {
  const Destination();

  @override
  List<Object?> get fields => const [];
}

final class OpenLibrary extends Destination {
  const OpenLibrary({this.tab, this.downloadedOnly = false, this.pick});

  /// Null: none is named, and the Library opens on the one it starts with.
  final MediaKind? tab;
  final bool downloadedOnly;

  /// Null: not pick mode.
  final PickPurpose? pick;

  @override
  List<Object?> get fields => [tab, downloadedOnly, pick];
}

final class OpenAlbum extends Destination {
  const OpenAlbum(this.album);

  final AlbumScope album;

  @override
  List<Object?> get fields => [album];
}

final class OpenArtist extends Destination {
  const OpenArtist(this.artist);

  final ArtistScope artist;

  @override
  List<Object?> get fields => [artist];
}

final class OpenRecentlyPlayed extends Destination {
  const OpenRecentlyPlayed({this.downloadedOnly = false});

  /// Where the page's own Downloaded filter starts.
  final bool downloadedOnly;

  @override
  List<Object?> get fields => [downloadedOnly];
}

final class OpenRecentlyAdded extends Destination {
  const OpenRecentlyAdded({this.downloadedOnly = false});

  /// Where the page's own Downloaded filter starts.
  final bool downloadedOnly;

  @override
  List<Object?> get fields => [downloadedOnly];
}

final class OpenSearch extends Destination {
  const OpenSearch();
}

final class OpenSeeAll extends Destination {
  const OpenSeeAll(
    this.kind, {
    this.downloadedOnly = false,
    this.isFilteredByOffline = false,
  }) : assert(
         downloadedOnly || !isFilteredByOffline,
         'only an ON can have been applied by offline',
       );

  final SeeAllKind kind;

  /// Where the page's own Downloaded filter starts.
  final bool downloadedOnly;

  /// Whether only being offline turned [downloadedOnly] on, so that it goes off
  /// again with the connection.
  final bool isFilteredByOffline;

  @override
  List<Object?> get fields => [kind, downloadedOnly, isFilteredByOffline];
}

final class OpenGetInfo extends Destination {
  const OpenGetInfo(this.subject);

  final LibraryScope subject;

  @override
  List<Object?> get fields => [subject];
}

final class OpenEditConflict extends Destination {
  const OpenEditConflict();
}

/// The pop-up that lists every notification.
final class OpenNotifications extends Destination {
  const OpenNotifications();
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

/// The licences of the typefaces and packages in the app.
final class OpenLicences extends Destination {
  const OpenLicences();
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

  @override
  List<Object?> get fields => [batchUuid, itemUuid];
}

final class OpenUploadReview extends Destination {
  OpenUploadReview({
    required this.batchUuid,
    this.runId,
    this.startAt,
    List<String> moreBatches = const [],
  }) : moreBatches = List.unmodifiable(moreBatches);

  final String batchUuid;

  /// Null: the batch belongs to no upload run.
  final String? runId;

  /// The item to start at; null: the first that needs review.
  final String? startAt;

  /// Batches to review after [batchUuid], in order.
  final List<String> moreBatches;

  @override
  List<Object?> get fields => [batchUuid, runId, startAt, moreBatches];
}

final class OpenManageLibrary extends Destination {
  const OpenManageLibrary();
}

final class OpenDeletionReview extends Destination {
  const OpenDeletionReview(this.request);

  final DeletionRequest request;

  @override
  List<Object?> get fields => [request];
}

/// The deletion history page: jobs and receipts.
final class OpenDeletionJobs extends Destination {
  const OpenDeletionJobs();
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

  @override
  List<Object?> get fields => [scope];
}

final class OpenStats extends Destination {
  const OpenStats();
}

final class OpenRanking extends Destination {
  const OpenRanking(this.kind, this.range);

  final ItemKind kind;

  /// The period the ranking starts on.
  final StatsRange range;

  @override
  List<Object?> get fields => [kind, range];
}

final class OpenChangeServer extends Destination {
  const OpenChangeServer();
}

final class OpenItemMenu extends Destination {
  const OpenItemMenu(this.subject, this.anchor);

  final ItemMenuSubject subject;

  /// The row's global rectangle.
  final Rect anchor;

  @override
  List<Object?> get fields => [subject, anchor];
}

/// A page that opens outside the app.
final class OpenExternalLink extends Destination {
  const OpenExternalLink(this.link);

  final LastfmLink link;

  @override
  List<Object?> get fields => [link];
}
