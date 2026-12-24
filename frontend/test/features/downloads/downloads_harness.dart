import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/damaged_downloads_provider.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:riverpod/misc.dart' show Override, ProviderListenable;
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/download_job.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/queued_toasts.dart';
import '../../repositories/catalog_seed.dart';

/// The Downloads page over a small library, with a download manager whose jobs
/// and answers the test sets.
///
/// Moth (9) has the tracks m1 to m5 and Air (7) a1 to a3. Of the tracks of
/// Trees (20), whose ids sort the other way round than their titles, a test
/// puts on the device what it needs with [keep]; none is there at the start.
class DownloadsHarness extends LibraryHarness {
  DownloadsHarness._({required super.offline});

  static Future<DownloadsHarness> create({bool offline = false}) async {
    final harness = DownloadsHarness._(offline: offline);
    await harness.start();
    return harness;
  }

  final downloads = SteeredDownloads();
  late final reads = HeldReads(db);
  final _isUnserved = testValue(false);
  final _quality = testValue('192');
  ProviderSubscription<DownloadsState>? _page;

  @override
  List<Override> get overrides => [
    downloadManagerProvider.overrideWithValue(downloads),
    browseRepositoryProvider.overrideWithValue(reads),
    downloadQualityProvider.overrideWith((ref) => ref.watch(_quality)),
    streamsUnavailableNowProvider.overrideWith(
      (ref) => ref.watch(offlineModeProvider) || ref.watch(_isUnserved),
    ),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seed.artist(4, 'Ann');
    await seed.album(9, artistId: 4, name: 'Moth');
    await seed.album(7, artistId: 4, name: 'Air');
    await seed.album(20, artistId: 4, name: 'Trees');
    for (final (album, name, uuids) in const [
      (9, 'Moth', ['m1', 'm2', 'm3', 'm4', 'm5']),
      (7, 'Air', ['a1', 'a2', 'a3']),
    ]) {
      for (final uuid in uuids) {
        await seed.track(uuid, artistId: 4, albumId: album, albumName: name);
      }
    }
    for (final (uuid, title, art) in const [
      ('t6', 'Alder', 31),
      ('t5', 'Birch', null),
      ('t4', 'Cedar', null),
      ('t3', 'Dogwood', null),
      ('t2', 'Elm', 32),
      ('t1', 'Fir', null),
    ]) {
      await seed.track(
        uuid,
        title: title,
        artistId: 4,
        artistName: 'Ann',
        albumId: 20,
        albumName: 'Trees',
        art: art,
        codec: 'mp3',
      );
    }
  }

  /// Puts the track [uuid] on the device. With [changed] the server has a
  /// newer one since, with [damaged] the file does not play.
  Future<void> keep(
    String uuid, {
    bool changed = false,
    bool damaged = false,
    String? quality,
    String? codec,
    int? kbps,
    int? bytes,
  }) =>
      (db.update(db.tracks)..where((track) => track.uuidId.equals(uuid))).write(
        TracksCompanion(
          filePath: Value('/local/$uuid.flac'),
          damagedFilePath: Value(damaged ? '/local/$uuid.flac' : null),
          downloadedAtRevision: const Value(1),
          revision: Value(changed ? 2 : 1),
          downloadedQuality: Value(quality),
          downloadedCodec: Value(codec),
          downloadedBitrateKbps: Value(kbps),
          fileSizeBytes: Value(bytes),
        ),
      );

  /// Listens to the page, as its view does until [leave].
  DownloadsState listen() =>
      (_page ??= container.listen(downloadsStateProvider, (_, _) {})).read();

  void leave() {
    _page!.close();
    _page = null;
  }

  /// Listens to the page until all that the library knows for it is read.
  Future<DownloadsState> open() async {
    listen();
    for (final provider in <ProviderListenable<AsyncValue<Object?>>>[
      staleDownloadsProvider,
      damagedDownloadsProvider,
      downloadedStatsProvider,
      albumDownloadCountsProvider(9),
    ]) {
      await firstState(
        provider,
        (read) => read.hasValue,
        describe: (read) => '$read',
      );
    }
    await container.pump();
    return state;
  }

  DownloadsState get state => container.read(downloadsStateProvider);

  DownloadsCommands get commands => container.read(downloadsCommandsProvider);

  /// The first state that [matches]. Fails with the last one when none does.
  Future<DownloadsState> shows(bool Function(DownloadsState state) matches) =>
      firstState(downloadsStateProvider, matches, describe: _describe);

  /// The server gives this device nothing, or something again, while the app
  /// is online.
  set isUnserved(bool value) => container.read(_isUnserved.notifier).set(value);

  set downloadQuality(String quality) =>
      container.read(_quality.notifier).set(quality);

  List<ToastMessage> get toasts => queuedToasts(container);

  List<String> get toastTexts => [for (final toast in toasts) toast.message];
}

/// A download manager over a real [DownloadQueue], which records the calls that
/// need the server or the disk.
class SteeredDownloads extends FakeDownloadManager {
  late DownloadQueue _queue = _queueOf(const []);

  DownloadQueue _queueOf(List<DownloadJob> jobs) => DownloadQueue()
    ..addAll(jobs)
    ..addListener(notifyListeners);

  @override
  DownloadQueueState get state => _queue.state;

  @override
  void put(List<DownloadJob> jobs) {
    _queue.dispose();
    _queue = _queueOf(jobs);
    notifyListeners();
  }

  final calls = <String>[];

  /// What each recorded call waits for before it ends.
  Future<void>? gate;

  /// What a recorded call throws, after [gate].
  Error? error;

  /// Whether the library still has the track that is tried again.
  bool isInLibrary = true;

  /// How many of the tracks to download again cannot be queued.
  int notQueued = 0;

  List<String> get ids => [for (final job in state.jobs) job.uuidId];

  Future<void> _record(String call) async {
    calls.add(call);
    final (gate, error) = (this.gate, this.error);
    await gate;
    if (error != null) throw error;
  }

  @override
  void cancelQueued(String uuidId) => _queue.cancelQueued(uuidId);

  @override
  void cancelQueuedJobs(Iterable<String> uuidIds) =>
      _queue.cancelQueuedJobs(uuidIds);

  @override
  Future<void> cancelActive(String uuidId) async {
    if (state.active.any((job) => job.uuidId == uuidId)) {
      _queue.removeJob(uuidId);
    }
  }

  @override
  void clearFinished() => _queue.clearFinished();

  @override
  Future<bool> retryFailed(String uuidId) async {
    final isInLibrary = this.isInLibrary;
    await _record('retry $uuidId');
    return isInLibrary;
  }

  @override
  Future<int> redownloadStale(
    List<TrackUI> tracks, {
    required String fallbackQuality,
  }) => _redownload('changed', tracks, fallbackQuality);

  @override
  Future<int> redownloadDamaged(
    List<TrackUI> tracks, {
    required String fallbackQuality,
  }) => _redownload('damaged', tracks, fallbackQuality);

  Future<int> _redownload(
    String kind,
    List<TrackUI> tracks,
    String fallbackQuality,
  ) async {
    final notQueued = this.notQueued;
    final ids = [for (final track in tracks) track.uuidId].join(',');
    await _record('$kind $ids else $fallbackQuality');
    return notQueued;
  }

  @override
  Future<void> deleteDownload(String uuidId) => _record('delete $uuidId');
}

/// The product's reads of the library, of which a test can hold up the changed
/// downloads.
class HeldReads extends BrowseRepository {
  HeldReads(super._db);

  /// What each further list of changed downloads waits for.
  Future<void>? changedGate;

  @override
  Stream<List<TrackUI>> watchStaleDownloads() =>
      super.watchStaleDownloads().asyncMap((tracks) async {
        await changedGate;
        return tracks;
      });
}

/// The job of a track that by default is in no album and has nothing known of
/// it that a row could leave out.
DownloadJob job(
  String uuid, {
  DownloadStatus status = const Queued(),
  String? title = 'Song',
  int? albumId,
  String? album,
  int? cover,
  double? seconds,
  int? masterBytes,
  String quality = '192',
  String? unsupportedCodec,
}) => trackJob(
  uuid,
  title: title,
  artist: 'Ann',
  albumId: albumId,
  artistId: 4,
  album: album,
  cover: cover,
  seconds: seconds,
  masterBytes: masterBytes,
  quality: quality,
  status: status,
  replacesFilePath: '/local/$uuid.flac',
  unsupportedCodec: unsupportedCodec,
);

/// The job of a track of Moth.
DownloadJob ofMoth(String uuid, {DownloadStatus status = const Queued()}) =>
    job(uuid, status: status, albumId: 9, album: 'Moth');

/// The job of a track of Air.
DownloadJob ofAir(String uuid, {DownloadStatus status = const Queued()}) =>
    job(uuid, status: status, albumId: 7, album: 'Air');

const refused = Failed(
  message: 'HTTP 403',
  serverSentence: 'Downloads are turned off for your account.',
  isFinal: true,
);
const failed = Failed(message: "FileSystemException: '/local/x.partial'");

String _describe(DownloadsState? state) => state == null
    ? 'nothing'
    : '${state.status}, offline: ${state.isOffline}, '
          'active ${[for (final row in state.active) row.id]}, '
          'queued ${[for (final row in state.queued) describeQueued(row)]}, '
          'finished ${[for (final row in state.finished) row.id]}, '
          'changed ${[for (final row in state.changed) row.id]}, '
          'damaged ${[for (final row in state.damaged) row.id]}, '
          'usage ${state.usage?.trackCount} ${state.usage?.bytes}';

/// `m1` for the row of a track, `Moth 2` for that of an album with two waiting.
String describeQueued(QueuedDownloadRow row) => switch (row) {
  QueuedTrackRow(:final id) => id,
  QueuedAlbumRow(:final title, :final queuedCount) => '$title $queuedCount',
};
