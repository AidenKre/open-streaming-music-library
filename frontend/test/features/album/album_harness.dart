import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/steered_library_harness.dart';
import '../../repositories/catalog_seed.dart';

const ann = ArtistScope(artistId: 4);
const air = AlbumScope(artistId: 4, albumId: 9);
const moth = AlbumScope(artistId: 4, albumId: 7);
const singles = AlbumScope(artistId: 4, albumId: 12);
const nameless = AlbumScope(artistId: 4, albumId: 15);
const long = AlbumScope(artistId: 4, albumId: 2);

/// The ids of Air's tracks 1 to 9, which sort the other way round.
const airTracks = ['i', 'h', 'g', 'f', 'e', 'd', 'c', 'b', 'a'];

/// How many tracks [long] has once it is seeded: more than two pages of rows.
const longTrackCount = 250;

/// Album pages over the library of one artist, Ann (4).
///
/// Air (9) has the tracks of [airTracks], 'Song 1' to 'Song 9', of which the
/// first ones are on the device. The two tracks of Moth (7), m1 and m2, are on
/// the device and differ in all their facts; what one of them lacks is not
/// known. The singles s1 form a grouping (12), and album 15, with n1, has no
/// name.
class AlbumHarness extends SteeredLibraryHarness {
  AlbumHarness._({
    required super.offline,
    required int onDevice,
    required super.codecs,
  }) : _onDevice = onDevice;

  /// Not listened to yet; [onDevice] is how many tracks of Air are on the
  /// device, and [codecs] what that can play.
  static Future<AlbumHarness> create({
    bool offline = false,
    int onDevice = 3,
    CodecSupport codecs = const CodecSupport.unknown(),
  }) async {
    final harness = AlbumHarness._(
      offline: offline,
      onDevice: onDevice,
      codecs: codecs,
    );
    await harness.start();
    return harness;
  }

  final int _onDevice;
  final _pages = <AlbumScope, ProviderSubscription<AlbumState>>{};

  @override
  Future<void> seed(CatalogSeed seed) async {
    await seed.artist(4, 'Ann');
    await seed.album(9, artistId: 4, name: 'Air', year: 1999);
    await seed.album(7, artistId: 4, name: 'Moth');
    await seed.album(12, artistId: 4, year: 2021, single: true);
    await seed.album(15, artistId: 4);
    for (final (index, uuid) in airTracks.indexed) {
      final isOnDevice = index < _onDevice;
      await seed.track(
        uuid,
        title: 'Song ${index + 1}',
        artistId: 4,
        artistName: 'Ann',
        albumId: 9,
        albumName: 'Air',
        trackNumber: index + 1,
        art: index == 0 ? 31 : null,
        codec: 'flac',
        sampleRate: 48000,
        downloaded: isOnDevice,
        fileSize: isOnDevice ? 4000 : null,
        quality: isOnDevice ? '320' : null,
      );
    }
    await seed.track(
      'm1',
      title: 'Dust',
      artistId: 4,
      artistName: 'Ann',
      albumId: 7,
      duration: 200,
      codec: 'flac',
      downloaded: true,
      fileSize: 500,
      quality: 'original',
    );
    await seed.track(
      'm2',
      artistId: 4,
      artistName: 'Ann & Bo',
      albumId: 7,
      codec: 'mp3',
      sampleRate: 48000,
      downloaded: true,
      quality: '128',
      unknown: const {'title', 'duration', 'track_number'},
    );
    await seed.track('s1', artistId: 4, albumId: 12);
    await seed.track('n1', artistId: 4, albumId: 15);
  }

  /// Adds the album [long] with [tracks] tracks, 'long-0' the last of them.
  Future<void> seedLongAlbum({int tracks = longTrackCount}) => seedLibrary(db, [
    for (var n = 1; n <= tracks; n++)
      SeedTrack(
        uuid: 'long-${tracks - n}',
        title: 'Part $n',
        artistId: 4,
        artist: 'Ann',
        albumId: 2,
        album: 'Long',
        trackNumber: n,
      ),
  ]);

  /// Listens to the page of [album], as its view does until [leave].
  AlbumState listen([AlbumScope album = air]) =>
      (_pages[album] ??= container.listen(
        albumStateProvider(album),
        (_, _) {},
      )).read();

  void leave([AlbumScope album = air]) => _pages.remove(album)!.close();

  /// Listens to the page of [album] until it shows all that the library knows
  /// of it.
  Future<AlbumState> open([AlbumScope album = air]) async {
    listen(album);
    await shows((state) => state.status == const ReadyStatus(), album: album);
    await firstState(
      albumDownloadCountsProvider(album.albumId),
      (counts) => counts.hasValue,
      describe: (counts) => '$counts',
    );
    await container.pump();
    return state(album);
  }

  AlbumState state([AlbumScope album = air]) =>
      container.read(albumStateProvider(album));

  AlbumCommands commands([AlbumScope album = air]) =>
      container.read(albumCommandsProvider(album));

  /// The first state of the page of [album] that [matches]. Fails with the last
  /// state when none does, and at once when the page cannot be built.
  Future<AlbumState> shows(
    bool Function(AlbumState state) matches, {
    AlbumScope album = air,
  }) => firstState(albumStateProvider(album), matches, describe: _describe);

  /// The first form of the row [id] of Air that [matches].
  Future<AlbumTrackRow> showsRow(
    String id,
    bool Function(AlbumTrackRow row) matches,
  ) async => (await shows((state) {
    final row = state.rowOrNull(id);
    return row != null && matches(row);
  })).row(id);

  /// Presses what starts an action, and waits until that has ended.
  Future<void> run(
    void Function(AlbumCommands commands) press, {
    AlbumScope album = air,
  }) async {
    final before = actions.calls.length;
    press(commands(album));
    await turnsUntil(
      () => actions.calls.length > before && !state(album).isBusy,
      reason: 'an action after ${actions.calls}',
    );
  }

  /// Presses Delete downloads of Air and waits for its question.
  Future<ConfirmPrompt> askToDelete() async {
    final before = container.read(activePromptProvider);
    commands().pressDeleteDownloads();
    final question = await firstState(
      activePromptProvider,
      (prompt) => prompt != null && !identical(prompt, before),
      describe: (prompt) => 'the question ${prompt?.title}',
    );
    return question!;
  }

  List<ToastMessage> get toasts => queuedToasts(container);

  /// Every change of a download the download manager tells of.
  void putDownload(String uuid, DownloadStatus status) =>
      downloads.put([downloadJob(uuid, status)]);

  Future<void> retitle(String uuid, String title) =>
      writeMetadata(uuid, TrackmetadataCompanion(title: Value(title)));

  /// Gives [uuid] another place in its album, as a sync does.
  Future<void> renumber(String uuid, int trackNumber) => writeMetadata(
    uuid,
    TrackmetadataCompanion(trackNumber: Value(trackNumber)),
  );

  Future<void> moveTo(AlbumScope album, String uuid) => writeMetadata(
    uuid,
    TrackmetadataCompanion(albumId: Value(album.albumId)),
  );
}

/// The page of an album of 600 tracks, 'long-599' first, of which it has read
/// the first 550, down to 'long-50', with the rows [ticked] selected.
Future<AlbumHarness> openLongAlbum({required List<String> ticked}) async {
  final h = await AlbumHarness.create();
  await h.seedLongAlbum(tracks: 600);
  await h.open(long);
  for (var read = 100; read <= 550; read += 50) {
    h.commands(long).loadMore();
    await h.shows((state) => state.rows.length == read, album: long);
  }
  h.commands(long).pressSelect();
  ticked.forEach(h.commands(long).tapRow);
  await h.shows((state) => state.selected.length == ticked.length, album: long);
  return h;
}

/// A sync that puts the track [uuid], not read yet, first in the album, so that
/// the last row read is out of what the page has read.
Future<void> syncToFront(AlbumHarness h, String uuid) async {
  await h.renumber(uuid, 0);
  await h.shows((state) => state.rows.first.id == uuid, album: long);
}

extension AlbumRows on AlbumState {
  AlbumTrackRow? rowOrNull(String id) =>
      rows.where((row) => row.id == id).firstOrNull;

  AlbumTrackRow row(String id) => rowOrNull(id)!;

  List<String> get ids => [for (final row in rows) row.id];

  List<String> get selected => [
    for (final row in rows)
      if (row.isSelected) row.id,
  ];
}

String _describe(AlbumState? state) => state == null
    ? 'nothing'
    : '${state.status}, ${state.header?.title}, '
          'on the device ${state.header?.downloadedCount}, '
          '${state.rows.length} rows, then ${state.moreStatus}, '
          'can play: ${state.canPlay} (${state.playOffReason}), '
          'offers download: ${state.offersDownload}, '
          'delete: ${state.offersDeleteDownloads}, busy: ${state.isBusy}, '
          'selecting: ${state.selected}, together ${state.selection?.fields}, '
          'first rows '
          '${[for (final row in state.rows.take(9)) _describeRow(row)]}';

String _describeRow(AlbumTrackRow row) =>
    '${row.id} ${row.title} ${row.download} '
    'offers download: ${row.offersDownload}, can play: ${row.canPlay}, '
    'playing: ${row.isPlaying}, converting: ${row.isConverting}';
