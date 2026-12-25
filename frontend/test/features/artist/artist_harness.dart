import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/repositories/playable_list_repository.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/library_seed.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/steered_library_harness.dart';
import '../../repositories/catalog_seed.dart';

const ann = ArtistScope(artistId: 4);
const bo = ArtistScope(artistId: 3);
const cy = ArtistScope(artistId: 2);
const di = ArtistScope(artistId: 1);

/// Ann's tracks album by album from the oldest, then her singles.
const annTracks = [
  ...['g', 'f1', 'f2', 'e', 'd', 'c', 'b', 'a'],
  ...['s5', 's4', 's3', 's2', 's1'],
];

/// How many tracks [ArtistHarness.seedLongAlbum] adds: more than two pages of
/// rows.
const longTrackCount = 120;

/// The pages of four artists. Ann (4) has 13 tracks of 3 minutes, whose ids
/// sort the other way round than their album's years:
///
/// | album          | tracks                | added    |
/// | Moth 21, 1990  | g 'Quill'             | 800      |
/// | Air 25, 1995   | f1 'Yarrow' f2 'Wren' | 100, 600 |
/// | Bark 24, 1995  | e 'Vine'              | 400      |
/// | Fern 22, 2001  | d 'Umber'             | 500      |
/// | Elm 23, 2004   | c 'Thorn'             | 900      |
/// | Dune 20, 2010  | b 'Sand'              | 300      |
/// | Cove 26        | a 'Reed'              | 700      |
/// | singles, 1985  | s5 'Kite'             | 750      |
/// | singles, 1999  | s4 'Ivy' s3 'Jade'    | 550, 950 |
/// | singles, 2012  | s2 'Hail'             | 650      |
/// | singles        | s1 'Lark'             | 850      |
///
/// Bo (3) has only the album Xylo (40) with x, Cy (2) only the singles z1
/// 'Beam', of 2003, and z2 'Arch', of 2008, and Di (1) nothing.
class ArtistHarness extends SteeredLibraryHarness {
  ArtistHarness._({
    required super.offline,
    required Set<String> onDevice,
    required super.codecs,
  }) : _onDevice = onDevice;

  /// Not listened to yet. The tracks [onDevice] are downloaded.
  static Future<ArtistHarness> create({
    bool offline = false,
    Set<String> onDevice = const {'f2', 'c', 's3'},
  }) async {
    final harness = ArtistHarness._(
      offline: offline,
      onDevice: onDevice,
      codecs: const CodecSupport.unknown(),
    );
    await harness.start();
    return harness;
  }

  final Set<String> _onDevice;
  final _pages = <ArtistScope, ProviderSubscription<ArtistState>>{};

  @override
  Future<void> seed(CatalogSeed seed) async {
    for (final (id, name) in [(4, 'Ann'), (3, 'Bo'), (2, 'Cy'), (1, 'Di')]) {
      await seed.artist(id, name);
    }
    for (final (id, name, year) in const [
      (21, 'Moth', 1990),
      (25, 'Air', 1995),
      (24, 'Bark', 1995),
      (22, 'Fern', 2001),
      (23, 'Elm', 2004),
      (20, 'Dune', 2010),
      (26, 'Cove', null),
      (35, null, 1985),
      (34, null, 1999),
      (33, null, 2012),
      (32, null, null),
    ]) {
      await seed.album(
        id,
        artistId: 4,
        name: name,
        year: year,
        single: name == null,
      );
    }
    await seed.album(40, artistId: 3, name: 'Xylo', year: 1970);
    await seed.album(42, artistId: 2, single: true);
    for (final (uuid, title, artist, album, number, year, added) in const [
      ('g', 'Quill', 4, 21, 1, 1990, 800),
      ('f1', 'Yarrow', 4, 25, 1, 1995, 100),
      ('f2', 'Wren', 4, 25, 2, 1995, 600),
      ('e', 'Vine', 4, 24, 1, 1995, 400),
      ('d', 'Umber', 4, 22, 1, 2001, 500),
      ('c', 'Thorn', 4, 23, 1, 2004, 900),
      ('b', 'Sand', 4, 20, 1, 2010, 300),
      ('a', 'Reed', 4, 26, 1, null, 700),
      ('s5', 'Kite', 4, 35, 1, 1985, 750),
      ('s4', 'Ivy', 4, 34, 1, 1999, 550),
      ('s3', 'Jade', 4, 34, 1, 1999, 950),
      ('s2', 'Hail', 4, 33, 1, 2012, 650),
      ('s1', 'Lark', 4, 32, 1, null, 850),
      ('x', 'Glow', 3, 40, 1, 1970, 999),
      ('z1', 'Beam', 2, 42, 1, 2003, 10),
      ('z2', 'Arch', 2, 42, 1, 2008, 20),
    ]) {
      await seed.track(
        uuid,
        title: title,
        artistId: artist,
        albumId: album,
        trackNumber: number,
        year: year,
        createdAt: added,
        art: uuid == 'g' ? 71 : null,
        downloaded: _onDevice.contains(uuid),
      );
    }
  }

  /// Adds the album Long, of no known year, to Ann's: 'long-119' is its first
  /// track.
  Future<void> seedLongAlbum() => seedLibrary(db, [
    for (var n = 1; n <= longTrackCount; n++)
      SeedTrack(
        uuid: 'long-${longTrackCount - n}',
        title: 'Part $n',
        artistId: 4,
        artist: 'Ann',
        albumId: 2,
        album: 'Long',
        trackNumber: n,
      ),
  ]);

  /// A sync brings Ann the album Oak, the oldest of hers, with the track h.
  Future<void> seedOldest() async {
    final seed = CatalogSeed(db);
    await seed.album(27, artistId: 4, name: 'Oak', year: 1960);
    await seed.track('h', artistId: 4, albumId: 27, year: 1960);
  }

  /// A sync brings Cy, who had left the library, again with the single z1.
  Future<void> seedCyAgain() async {
    final seed = CatalogSeed(db);
    await seed.artist(2, 'Cy');
    await seed.album(42, artistId: 2, single: true);
    await seed.track('z1', title: 'Beam', artistId: 2, albumId: 42);
  }

  /// A sync gives the artist [id] another name.
  Future<void> rename(int id, String name) =>
      (db.update(db.artists)..where((artist) => artist.id.equals(id))).write(
        ArtistsCompanion(name: Value(name)),
      );

  /// Listens to the page of [artist], as its view does until [leave].
  ArtistState listen([ArtistScope artist = ann]) =>
      (_pages[artist] ??= container.listen(
        artistStateProvider(artist),
        (_, _) {},
      )).read();

  void leave([ArtistScope artist = ann]) => _pages.remove(artist)!.close();

  /// Listens to the page of [artist] until it shows all that the library knows
  /// of it.
  Future<ArtistState> open([ArtistScope artist = ann]) async {
    listen(artist);
    await firstState(
      artistDownloadCountsProvider(artist.artistId),
      (counts) => counts.hasValue,
      describe: (counts) => '$counts',
    );
    return showsRead(artist: artist);
  }

  /// Opens the full list of [section] and waits until it is read.
  Future<ArtistState> openList(
    ArtistSection section, {
    ArtistScope artist = ann,
  }) {
    commands(artist).setSection(section);
    return showsRead(artist: artist);
  }

  /// Waits until the page shows all that the library knows of what it shows.
  Future<ArtistState> showsRead({ArtistScope artist = ann}) => shows(
    (state) =>
        state.status == const ReadyStatus() &&
        state.header?.facts != null &&
        (state.canPlay ||
            state.playOffReason != null ||
            state.content.names.isEmpty) &&
        state.content.albums.every((album) => album.savedCounts != null),
    artist: artist,
  );

  ArtistState state([ArtistScope artist = ann]) =>
      container.read(artistStateProvider(artist));

  ArtistCommands commands([ArtistScope artist = ann]) =>
      container.read(artistCommandsProvider(artist));

  /// The first state of the page of [artist] that [matches]. Fails with the
  /// last state when none does, and at once when the page cannot be built.
  Future<ArtistState> shows(
    bool Function(ArtistState state) matches, {
    ArtistScope artist = ann,
  }) => firstState(artistStateProvider(artist), matches, describe: _describe);

  /// Presses what starts an action, and waits until that has ended.
  Future<void> run(
    void Function(ArtistCommands commands) press, {
    ArtistScope artist = ann,
  }) async {
    final before = actions.calls.length;
    press(commands(artist));
    await turnsUntil(
      () => actions.calls.length > before && !state(artist).isBusy,
      reason: 'an action after ${actions.calls}',
    );
  }

  /// The tracks of the list that was started last, in its order.
  Future<List<String>?> startedTracks() => container
      .read(playableListRepositoryProvider)
      .trackUuids(actions.lists.last, downloadedOnly: false);

  List<String> get toasts => [
    for (final ToastMessage(:message) in queuedToasts(container)) message,
  ];
}

extension ShownRows on ArtistContent {
  /// Every row that is shown, section by section.
  List<LibraryRow> get rows => switch (this) {
    ArtistOverview(:final albums, :final singles, :final tracks) => [
      ...albums,
      ...singles,
      ...tracks,
    ],
    ArtistFullList(:final rows) => rows,
  };

  List<LibraryAlbumRow> get albums => [...rows.whereType<LibraryAlbumRow>()];

  /// What the rows are called.
  List<String> get names => namesOf(rows);
}

List<String> namesOf(List<LibraryRow> rows) => [
  for (final row in rows)
    switch (row) {
      LibraryArtistRow(:final name) => name,
      LibraryAlbumRow(:final title) || LibraryTrackRow(:final title) => title,
    },
];

extension ShownParts on ArtistState {
  ArtistOverview get overview => content as ArtistOverview;

  ArtistFullList get list => content as ArtistFullList;

  /// The names on the overview by section.
  (List<String>, List<String>, List<String>) get overviewNames => (
    namesOf(overview.albums),
    namesOf(overview.singles),
    namesOf(overview.tracks),
  );

  LibraryAlbumRow album(String title) =>
      content.albums.singleWhere((album) => album.title == title);
}

String _describe(ArtistState? state) => state == null
    ? 'nothing'
    : '${state.status}, ${state.header?.fields}, offline: ${state.isOffline}, '
          '${state.content.runtimeType}, can play: ${state.canPlay} '
          '(${state.playOffReason}), busy: ${state.isBusy}, ${state.syncLine}, '
          'first rows ${state.content.names.take(20)}, saved '
          '${[for (final album in state.content.albums) album.savedCounts]}';
