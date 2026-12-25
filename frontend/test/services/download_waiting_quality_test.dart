// What a choice of a quality changes of the downloads that have not ended.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/download/track_downloader.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/local_cover_art_store.dart';

import '../helpers/fake_recents_pager.dart' show track;
import '../helpers/no_server_api.dart';
import '../helpers/test_database.dart';

/// Never ends a download, and makes no request and no file.
class _HeldDownloader extends TrackDownloader {
  _HeldDownloader({
    required super.db,
    required super.coverArtStore,
    required super.apiClient,
  }) : super(directoryProvider: () async => _nowhere);

  @override
  Future<DownloadOutcome> download({
    required DownloadJob job,
    required bool Function() generationCheck,
    required void Function(double progress) onProgress,
    required void Function(Future<void> Function() canceller) registerCanceller,
    required void Function() unregisterCanceller,
    bool Function()? isCancelled,
  }) => Completer<DownloadOutcome>().future;
}

final _nowhere = Directory('/nowhere');

/// The real manager, whose downloads wait until [start].
class _Rig {
  _Rig() {
    addTearDown(manager.dispose);
  }

  final _db = testDatabase();
  final _api = noServerApi();
  late final _covers = LocalCoverArtStore(_nowhere, _api);
  late final manager = DownloadManager(
    db: _db,
    coverArtStore: _covers,
    apiClient: _api,
    directoryProvider: () async => _nowhere,
    downloader: _HeldDownloader(
      db: _db,
      coverArtStore: _covers,
      apiClient: _api,
    ),
    isOfflineFn: () => _isPaused,
  );
  var _isPaused = true;

  /// What waits now begins to load; what is queued later waits.
  void start() {
    _isPaused = false;
    manager.resumeIfPaused();
    _isPaused = true;
  }

  List<(String, String, bool)> get jobs => [
    for (final job in manager.state.jobs)
      (job.uuidId, job.requestedQuality, job.isActive),
  ];

  Future<DownloadResult> choose(List<TrackUI> tracks, String quality) =>
      manager.enqueueTracksAtQuality(tracks, quality: quality);

  Future<DownloadResult> byDefault(List<TrackUI> tracks, String quality) =>
      manager.enqueueTracks(tracks, quality: quality);
}

/// The track [uuid] with a file in [quality] on this device.
TrackUI _onDevice(String uuid, {required String quality}) {
  final folder = Directory.systemTemp.createTempSync('waiting_quality');
  addTearDown(() => folder.deleteSync(recursive: true));
  final file = File('${folder.path}/$uuid.mp3')..writeAsBytesSync([1]);
  return TrackUI(
    uuidId: uuid,
    createdAt: 0,
    lastUpdated: 0,
    revision: 1,
    title: uuid,
    duration: 1,
    bitrateKbps: null,
    sampleRateHz: null,
    channels: null,
    hasAlbumArt: false,
    filePath: file.path,
    downloadedQuality: quality,
  );
}

void main() {
  _choiceTests();
  _otherRequestTests();
  _resultTests();
}

void _choiceTests() {
  test('a chosen quality counts for downloads that wait in another one, each '
      'at its place in the line', () async {
    final rig = _Rig();
    await rig.byDefault([track('a'), track('b'), track('c')], 'original');
    await rig.choose([track('d'), track('c'), track('b')], '128');
    expect(rig.jobs, [
      ('a', 'original', false),
      ('b', '128', false),
      ('c', '128', false),
      ('d', '128', false),
    ]);
  });

  test('a download that loads, and one that waits in the chosen quality, are '
      'left alone', () async {
    final rig = _Rig();
    await rig.byDefault([track('a')], 'original');
    rig.start();
    await rig.byDefault([track('b')], '128');
    final before = rig.manager.state;
    await rig.choose([track('a'), track('b')], '128');
    expect(rig.manager.state, same(before));
    expect(rig.jobs, [('a', 'original', true), ('b', '128', false)]);
  });

  test('a download that begins to load while the files are looked for is left '
      'alone', () async {
    final rig = _Rig();
    await rig.byDefault([track('b')], 'original');
    final choice = rig.choose([
      _onDevice('a', quality: '320'),
      track('b'),
    ], '128');
    rig.start();
    await choice;
    expect(rig.jobs, [('b', 'original', true), ('a', '128', false)]);
  });

  test('the file on the device stays until the download in the quality that '
      'was chosen last is there', () async {
    final rig = _Rig();
    final onDevice = _onDevice('a', quality: '192');
    for (final quality in ['320', '128', '192']) {
      await rig.choose([onDevice], quality);
      expect(rig.jobs, [('a', quality, false)]);
      expect(rig.manager.state.jobs.single.replacesFilePath, onDevice.filePath);
    }
  });
}

void _otherRequestTests() {
  test('a download in the default quality changes none that waits', () async {
    final rig = _Rig();
    await rig.choose([track('a')], '128');
    await rig.byDefault([track('a'), track('b')], 'original');
    expect(rig.jobs, [('a', '128', false), ('b', 'original', false)]);
  });

  test('a changed or damaged track that is downloaded again keeps the quality '
      'in which it waits', () async {
    final rig = _Rig();
    await rig.choose([track('a')], '320');
    for (final again in [
      rig.manager.redownloadStale,
      rig.manager.redownloadDamaged,
    ]) {
      expect(await again([track('a')], fallbackQuality: '192'), 0);
      expect(rig.jobs, [('a', '320', false)]);
    }
  });
}

void _resultTests() {
  test('a request tells how many tracks it queued or changed, and how many '
      'wait or load already', () async {
    final rig = _Rig();
    final onDevice = _onDevice('d', quality: '128');
    final tracks = [track('a'), track('b'), track('b'), onDevice];
    expect(await rig.byDefault([track('a')], '128'), (queued: 1, underWay: 0));
    rig.start();
    expect(await rig.byDefault(tracks, 'original'), (queued: 1, underWay: 1));
    expect(await rig.byDefault(tracks, 'original'), (queued: 0, underWay: 2));
    expect(await rig.choose(tracks, '128'), (queued: 1, underWay: 1));
    expect(await rig.choose(tracks, '128'), (queued: 0, underWay: 2));
    expect(await rig.byDefault([onDevice], '320'), (queued: 0, underWay: 0));
    expect(await rig.choose([onDevice], '128'), (queued: 0, underWay: 0));
    expect(await rig.choose([onDevice], '320'), (queued: 1, underWay: 0));
  });
}
