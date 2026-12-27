import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
import 'package:frontend/features/item_menu/viewmodel/item_menu_state.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the item of a menu.
typedef ItemMenuReading = ({
  /// What the menu was opened on, as the library holds it now.
  ItemMenuSubject subject,
  ItemMenuHead? head,
  ItemMenuFacts facts,

  /// Whether the item was looked up and the library does not have it.
  bool isGone,
});

/// Reads the item of [subject], and has the caller of [ref] built again when
/// any of it changes. The number of tracks of an album or an artist is in the
/// head only where the menu [isAnchored]: a sheet has no room for it.
ItemMenuReading watchItemMenuReading(
  Ref ref,
  ItemMenuSubject subject, {
  required bool isAnchored,
}) => switch (subject.scope) {
  final TrackScope scope => _watchTrack(ref, subject, scope),
  final AlbumScope scope => _watchAlbum(
    ref,
    subject,
    scope,
    isAnchored: isAnchored,
  ),
  final ArtistScope scope => _watchArtist(
    ref,
    subject,
    scope,
    isAnchored: isAnchored,
  ),
  TracksScope() => subject.refusePickedList(),
};

bool _watchIsCurrentEntry(Ref ref, ItemMenuSubject subject) =>
    switch (subject) {
      LibraryItemSubject() => false,
      QueueEntrySubject(:final entryId) =>
        ref.watch(queuePlayerProvider.select((s) => s.queue.currentItemId)) ==
            entryId,
    };

ItemMenuReading _watchTrack(
  Ref ref,
  ItemMenuSubject subject,
  TrackScope opened,
) {
  final uuid = opened.track.uuidId;
  final read = ref.watch(libraryTrackProvider(uuid));
  final track = read.value ?? opened.track;
  final scope = TrackScope(track);
  return (
    subject: switch (subject) {
      LibraryItemSubject(:final downloadedOnly) => LibraryItemSubject(
        scope,
        downloadedOnly: downloadedOnly,
      ),
      QueueEntrySubject(:final entryId) => QueueEntrySubject(
        entryId: entryId,
        scope: scope,
      ),
    },
    head: ItemMenuHead(
      title: trackTitleOrUnknown(track.title),
      subtitle: joinKnownFacts([track.artist, track.album]),
      coverArtId: track.coverArtId,
    ),
    facts: ItemMenuFacts(
      availability: ref.watch(playbackAvailabilityProvider(scope)),
      downloadedCount: track.isDownloaded ? 1 : 0,
      offersConvert: ref.watch(conversionAvailableProvider(track.codec)),
      isOffline: ref.watch(offlineModeProvider),
      conversion: ref.watch(
        conversionJobsProvider.select(
          (jobs) => jobs
              .where((job) => job.uuidId == uuid && job.isActive)
              .firstOrNull,
        ),
      ),
      isDamaged: track.isDownloadDamaged,
      isCurrentEntry: _watchIsCurrentEntry(ref, subject),
    ),
    isGone: read.isGone,
  );
}

ItemMenuReading _watchAlbum(
  Ref ref,
  ItemMenuSubject subject,
  AlbumScope scope, {
  required bool isAnchored,
}) {
  final read = ref.watch(albumSummaryProvider(scope));
  final counts = ref.watch(albumDownloadCountsProvider(scope.albumId)).value;
  // The counts are of a guest's tracks too, which a delete leaves. Waiting for
  // both has Play and Delete downloads come on together.
  final downloaded = counts == null ? null : read.value?.downloadedCount;
  return (
    subject: switch (read.value) {
      final summary? => LibraryItemSubject(
        summary.scope,
        downloadedOnly: subject.downloadedOnly,
      ),
      null => subject,
    },
    head: switch (read.value) {
      AlbumSummary(:final album, :final trackCount) => ItemMenuHead(
        title: albumDetailTitle(album),
        subtitle: joinKnownFacts([
          album.artist,
          album.year?.toString(),
          if (isAnchored) MediaKind.tracks.countLine(trackCount),
        ]),
        coverArtId: album.coverArtId,
      ),
      null => null,
    },
    facts: _collectionFacts(ref, scope, downloaded),
    isGone: read.isGone,
  );
}

ItemMenuReading _watchArtist(
  Ref ref,
  ItemMenuSubject subject,
  ArtistScope scope, {
  required bool isAnchored,
}) {
  final read = ref.watch(artistSummaryProvider(scope.artistId));
  final counts = ref.watch(artistDownloadCountsProvider(scope.artistId)).value;
  return (
    subject: subject,
    head: switch (read.value) {
      (:final artist, :final albums, :final singles) => ItemMenuHead(
        title: artist.name,
        subtitle: joinKnownFacts([
          'Artist',
          if (albums > 0) MediaKind.albums.countLine(albums),
          if (singles > 0) MediaKind.singles.countLine(singles),
          if (isAnchored && counts != null)
            MediaKind.tracks.countLine(counts.total),
        ]),
        coverArtId: artist.coverArtId,
      ),
      null => null,
    },
    facts: _collectionFacts(ref, scope, counts?.downloaded),
    isGone: read.isGone,
  );
}

ItemMenuFacts _collectionFacts(Ref ref, LibraryScope scope, int? downloaded) =>
    ItemMenuFacts(
      availability: ref.watch(playbackAvailabilityProvider(scope)),
      downloadedCount: downloaded,
      offersConvert: false,
      isOffline: ref.watch(offlineModeProvider),
    );
