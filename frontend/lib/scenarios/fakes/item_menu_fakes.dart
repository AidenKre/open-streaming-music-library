import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';

/// The sample library as the item menus read and change it, in memory. Nothing
/// of it plays, and nothing is on a disk or a server.
class ScenarioItems {
  ScenarioItems({
    this.isOffline = false,
    this.damagedUuid,
    this.convertingUuid,
    this.currentEntryId,
  }) : _onDevice = {
         for (final track in sampleLibrary.tracks)
           if (track.isDownloaded && track.uuidId != damagedUuid) track.uuidId,
       };

  final bool isOffline;

  /// The track with a damaged download.
  final String? damagedUuid;

  /// The track that the server is converting.
  final String? convertingUuid;

  /// The entry that the queue is at.
  final int? currentEntryId;

  final Set<String> _onDevice;
  final _gone = <String>{};
  final _changes = StreamController<void>.broadcast();

  List<TrackUI> tracksOf(LibraryScope scope) => [
    for (final track in switch (scope) {
      TrackScope(:final track) => [track],
      TracksScope(:final tracks) => tracks,
      AlbumScope(:final albumId) => sampleLibrary.tracks.where(
        (track) => track.albumId == albumId,
      ),
      ArtistScope(:final artistId) => sampleLibrary.tracks.where(
        (track) => track.artistId == artistId,
      ),
    })
      if (!_gone.contains(track.uuidId)) track,
  ];

  void addDownloads(LibraryScope scope) {
    _onDevice.addAll(tracksOf(scope).map((track) => track.uuidId));
    _changes.add(null);
  }

  void deleteDownloads(LibraryScope scope) {
    _onDevice.removeAll(tracksOf(scope).map((track) => track.uuidId));
    _changes.add(null);
  }

  /// The server deletes the tracks of [scope], as a sync tells.
  void removeFromLibrary(LibraryScope scope) {
    _gone.addAll(tracksOf(scope).map((track) => track.uuidId));
    _changes.add(null);
  }

  List<Override> get overrides => [
    libraryTrackProvider.overrideWith((ref, uuid) {
      _follow(ref);
      return Stream.value(_trackNow(uuid));
    }),
    albumSummaryProvider.overrideWith((ref, album) {
      _follow(ref);
      return Stream.value(_summaryOf(album));
    }),
    artistSummaryProvider.overrideWith((ref, id) {
      _follow(ref);
      return Stream.value((
        artist: sampleLibrary.artists.firstWhere((it) => it.id == id),
        albums: sampleLibrary.albums.where((it) => it.artistId == id).length,
        singles: sampleLibrary.singles.where((it) => it.artistId == id).length,
      ));
    }),
    albumDownloadCountsProvider.overrideWith((ref, id) {
      _follow(ref);
      return AsyncData(_countsOf(AlbumScope(artistId: 0, albumId: id)));
    }),
    artistDownloadCountsProvider.overrideWith((ref, id) {
      _follow(ref);
      return AsyncData(_countsOf(ArtistScope(artistId: id)));
    }),
    playbackAvailabilityProvider.overrideWith((ref, scope) {
      _follow(ref);
      final (:downloaded, :total) = _countsOf(scope);
      return PlaybackAvailability.of(
        offline: isOffline,
        downloaded: downloaded,
        total: total,
      );
    }),
    conversionAvailableProvider.overrideWith((ref, _) => !isOffline),
    conversionJobsProvider.overrideWithBuild(
      (_, _) => [
        if (convertingUuid case final uuid?)
          ConversionJob(
            jobId: 1,
            uuidId: uuid,
            targetCodec: 'opus',
            targetContainer: 'ogg',
            status: const ConversionRunning(),
          ),
      ],
    ),
    queuePlayerProvider.overrideWithBuild(
      (_, _) => AudioState(
        queue: QueueSlice(sessionId: 1, currentItemId: currentEntryId),
      ),
    ),
    libraryActionsProvider.overrideWith(
      (ref) => ScenarioLibraryActions(ref, this),
    ),
  ];

  void _follow(Ref ref) {
    final changes = _changes.stream.listen((_) => ref.invalidateSelf());
    ref.onDispose(() => unawaited(changes.cancel()));
  }

  ({int downloaded, int total}) _countsOf(LibraryScope scope) {
    final tracks = tracksOf(scope);
    return (
      downloaded: tracks.where((it) => _onDevice.contains(it.uuidId)).length,
      total: tracks.length,
    );
  }

  AlbumSummary? _summaryOf(AlbumScope scope) {
    final tracks = tracksOf(scope);
    if (tracks.isEmpty) return null;
    return AlbumSummary(
      album: sampleLibrary.albums.firstWhere((it) => it.id == scope.albumId),
      trackCount: tracks.length,
      duration: null,
      codec: tracks.first.codec,
      sampleRateHz: tracks.first.sampleRateHz,
      downloadedCount: _countsOf(scope).downloaded,
      downloadedBytes: null,
      downloadedQuality: null,
    );
  }

  /// The track [uuid] with its download as it is now.
  TrackUI? _trackNow(String uuid) {
    if (_gone.contains(uuid)) return null;
    final track = sampleLibrary.tracks.firstWhere((it) => it.uuidId == uuid);
    final path = 'sample/$uuid.m4a';
    return TrackUI(
      uuidId: uuid,
      createdAt: track.createdAt,
      lastUpdated: track.lastUpdated,
      title: track.title,
      artist: track.artist,
      album: track.album,
      artistId: track.artistId,
      albumId: track.albumId,
      codec: track.codec,
      duration: track.duration,
      bitrateKbps: track.bitrateKbps,
      sampleRateHz: track.sampleRateHz,
      channels: track.channels,
      hasAlbumArt: false,
      filePath: _onDevice.contains(uuid) || uuid == damagedUuid ? path : null,
      damagedFilePath: uuid == damagedUuid ? path : null,
    );
  }
}

/// Says that all it is asked to play was accepted, and changes the downloads of
/// [ScenarioItems].
class ScenarioLibraryActions extends LibraryActions {
  ScenarioLibraryActions(super._ref, this._items);

  static const _started = Accepted(1);

  final ScenarioItems _items;

  @override
  Future<PlaybackOutcome> play(LibraryScope collection) async => _started;

  @override
  Future<PlaybackOutcome> shuffle(LibraryScope collection) async => _started;

  @override
  Future<PlaybackOutcome> playNext(LibraryScope scope) async {
    final tracks = _items.tracksOf(scope);
    return Accepted(
      1,
      addition: PlaysNext(
        PlayNextReceipt(
          sessionId: 1,
          itemIds: [for (final (index, _) in tracks.indexed) 100 + index],
        ),
        title: tracks.length == 1 ? tracks.single.title : null,
        playingTitle: sampleLibrary.playing.title,
      ),
    );
  }

  @override
  Future<PlaybackOutcome> addToQueue(LibraryScope scope) async {
    final tracks = _items.tracksOf(scope);
    return Accepted(
      1,
      addition: AddedToQueue(
        count: tracks.length,
        title: tracks.length == 1 ? tracks.single.title : null,
      ),
    );
  }

  @override
  Future<void> undoPlayNext(PlayNextReceipt receipt) async {}

  @override
  Future<void> download(LibraryScope scope) async => _items.addDownloads(scope);

  @override
  Future<void> deleteDownloads(LibraryScope scope) async =>
      _items.deleteDownloads(scope);
}
