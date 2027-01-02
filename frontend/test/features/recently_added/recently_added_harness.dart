import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/clock.dart';
import 'package:riverpod/misc.dart' show Override, ProviderListenable;
import 'package:riverpod/riverpod.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/library_row_name.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/steered_library_harness.dart';
import '../../repositories/catalog_seed.dart';

/// The page as `OpenRecentlyAdded` opens it.
const RecentlyAddedPageKey allPage = (tab: null, downloadedOnly: false);

/// The page as `OpenSeeAll` opens it on [tab].
RecentlyAddedPageKey pageOn(MediaKind tab, {bool downloadedOnly = false}) =>
    (tab: tab, downloadedOnly: downloadedOnly);

/// Home's section, wherever the harness takes a page.
const RecentlyAddedPageKey? homeSection = null;

/// How many tracks [RecentlyAddedHarness.create] adds with `hasMany`: more than
/// two pages of rows.
const manyCount = 120;

/// Every album: the title, the artist and the year. The id of an album is that
/// of some artist too.
const _albums = [
  (6, 'Air', 3, 1999),
  (5, 'Bark', 5, 1980),
  (4, 'Cove', 7, 2010),
  (3, 'Dune', 4, 1990),
  (2, 'Elm', 6, 1985),
  (1, 'Fern', 7, 1970),
];

/// Every artist, whose ids sort the other way round than the names.
const _artists = {7: 'Ann', 6: 'Bo', 5: 'Cy', 4: 'Di', 3: 'Eli', 2: 'Flo'};

/// The single grouping of an artist.
int _singlesOf(int artistId) => 20 + artistId;

/// What was added over a hundred days, one row a track, the newest first. The
/// album 0 is the single grouping of the artist:
///
/// | uuid | title | artist | album | year | days ago |
const _tracks = [
  ('z1', 'Hail', 7, 4, 2010, 0),
  ('y1', 'Gust', 5, 5, 1980, 10),
  ('x1', 'Fog', 2, 0, 2003, 17),
  ('w1', 'Ember', 4, 3, 1990, 24),
  ('v1', 'Dew', 6, 2, 1985, 40),
  ('u1', 'Cloud', 3, 6, 1999, 50),
  ('t1', 'Breeze', 6, 0, 2001, 60),
  ('s1', 'Ash', 2, 0, 1995, 70),
  ('r1', 'Ivy', 7, 1, 1970, 80),
  // Added at the same time, so the id of the album decides.
  ('p1', 'Kelp', 2, 0, 1950, 90),
  ('q1', 'Jade', 5, 0, 1960, 90),
  ('o1', 'Loam', 7, 4, 2010, 100),
];

/// The pages of what was added lately, and Home's section, over the library of
/// [_tracks].
class RecentlyAddedHarness extends SteeredLibraryHarness {
  RecentlyAddedHarness._({
    required super.offline,
    required Set<String> onDevice,
    required bool isEmpty,
    required bool hasSynced,
    required bool hasMany,
    required this.clock,
  }) : _onDevice = onDevice,
       _isEmpty = isEmpty,
       _hasSynced = hasSynced,
       _hasMany = hasMany,
       super(codecs: const CodecSupport.unknown());

  /// Nothing is listened to yet. The tracks [onDevice] are downloaded. With
  /// [hasMany] the artist Gil has the album Gale of [manyCount] tracks, 'Take
  /// 001' and so on, all older than the others and added at one time. Without
  /// [hasSynced] no complete sync has ended on the device.
  static Future<RecentlyAddedHarness> create({
    bool offline = false,
    Set<String> onDevice = const {'w1', 'q1', 'o1'},
    bool isEmpty = false,
    bool hasSynced = true,
    bool hasMany = false,
    FakeClock? clock,
  }) async {
    final harness = RecentlyAddedHarness._(
      offline: offline,
      onDevice: onDevice,
      isEmpty: isEmpty,
      hasSynced: hasSynced,
      hasMany: hasMany,
      clock: clock ?? FakeClock(),
    );
    await harness.start();
    return harness;
  }

  final Set<String> _onDevice;
  final bool _isEmpty;
  final bool _hasSynced;
  final bool _hasMany;
  final FakeClock clock;
  final _shown =
      <RecentlyAddedPageKey?, ProviderSubscription<RecentlyAddedState>>{};

  /// Every state [allPage] was in while it was listened to, oldest first.
  final states = <RecentlyAddedState>[];

  @override
  List<Override> get overrides => [
    ...super.overrides,
    clockProvider.overrideWithValue(clock),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    if (_hasSynced) await seedTestBinding(db, reconciled: true);
    if (_isEmpty) return;
    for (final MapEntry(key: id, value: name) in _artists.entries) {
      await seed.artist(id, name);
      await seed.album(_singlesOf(id), artistId: id, single: true);
    }
    for (final (id, name, artist, year) in _albums) {
      await seed.album(id, artistId: artist, name: name, year: year);
    }
    for (final (uuid, title, artist, album, year, daysAgo) in _tracks) {
      await add(
        uuid,
        title: title,
        artistId: artist,
        albumId: album == 0 ? _singlesOf(artist) : album,
        year: year,
        daysAgo: daysAgo,
      );
    }
    if (_hasMany) await _seedMany();
  }

  Future<void> _seedMany() => seedLibrary(db, [
    for (var n = 1; n <= manyCount; n++)
      SeedTrack(
        uuid: 'many-${'$n'.padLeft(3, '0')}',
        title: 'Take ${'$n'.padLeft(3, '0')}',
        artistId: 1,
        artist: 'Gil',
        albumId: 7,
        album: 'Gale',
      ),
  ]);

  /// A sync brings a track that was added [daysAgo].
  Future<void> add(
    String uuid, {
    required String title,
    required int artistId,
    required int albumId,
    int? year,
    int daysAgo = 0,
  }) => CatalogSeed(db).track(
    uuid,
    title: title,
    artistId: artistId,
    artistName: _artists[artistId],
    albumId: albumId,
    year: year,
    createdAt: clock.nowUtcMs() ~/ 1000 - Duration(days: daysAgo).inSeconds,
    downloaded: _onDevice.contains(uuid),
  );

  /// A sync brings an empty library Ann's album Cove with one track.
  Future<void> seedOneAlbum() => db.transaction(() async {
    final seed = CatalogSeed(db);
    await seed.artist(7, 'Ann');
    await seed.album(4, artistId: 7, name: 'Cove');
    await add('z1', title: 'Hail', artistId: 7, albumId: 4);
  });

  /// The user goes to another app and comes back.
  void leaveAppAndReturn() {
    container.read(appIsInFrontProvider.notifier)
      ..changed(false)
      ..changed(true);
  }

  ProviderListenable<RecentlyAddedState> _stateOf(RecentlyAddedPageKey? page) =>
      page == null
      ? recentlyAddedSectionStateProvider
      : recentlyAddedStateProvider(page);

  /// Listens to [page], as its view does until [leave].
  RecentlyAddedState listen([RecentlyAddedPageKey? page = allPage]) =>
      (_shown[page] ??= container.listen(_stateOf(page), (_, state) {
        if (page == allPage) states.add(state);
      })).read();

  void leave([RecentlyAddedPageKey? page = allPage]) =>
      _shown.remove(page)!.close();

  /// Listens to [page] until it shows all that the library knows of its first
  /// rows.
  Future<RecentlyAddedState> open([RecentlyAddedPageKey? page = allPage]) {
    listen(page);
    return shows((state) => state.isRead, page: page);
  }

  /// Presses [tab] and waits until all that the library knows of its first rows
  /// is there.
  Future<RecentlyAddedState> show(
    MediaKind? tab, {
    RecentlyAddedPageKey page = allPage,
  }) {
    commands(page).pressTab(tab);
    return shows((state) => state.tab == tab && state.isRead, page: page);
  }

  RecentlyAddedState state([RecentlyAddedPageKey? page = allPage]) =>
      container.read(_stateOf(page));

  RecentlyAddedCommands commands([RecentlyAddedPageKey? page = allPage]) =>
      container.read(
        page == null
            ? recentlyAddedSectionCommandsProvider
            : recentlyAddedCommandsProvider(page),
      );

  /// The first state of [page] that [matches]. Fails with the last state when
  /// none does, and at once when the page cannot be built.
  Future<RecentlyAddedState> shows(
    bool Function(RecentlyAddedState state) matches, {
    RecentlyAddedPageKey? page = allPage,
  }) => container.shows(_stateOf(page), matches, describe: _describe);

  /// Waits until [page] shows exactly the rows called [names].
  Future<RecentlyAddedState> showsRows(
    List<String> names, {
    RecentlyAddedPageKey? page = allPage,
  }) => shows((state) => state.names.join('|') == names.join('|'), page: page);

  /// Presses what starts an action, and waits until that has ended.
  Future<void> run(
    void Function(RecentlyAddedCommands commands) press, {
    RecentlyAddedPageKey? page = allPage,
  }) async {
    final before = actions.calls.length;
    press(commands(page));
    await turnsUntil(
      () => actions.calls.length > before && !state(page).isBusy,
      reason: 'an action after ${actions.calls}',
    );
  }
}

extension ShownRows on RecentlyAddedState {
  /// Null on All.
  MediaKind? get tab => switch (content) {
    RecentlyAddedOverview() => null,
    RecentlyAddedList(:final kind) => kind,
  };

  RecentlyAddedList get list => content as RecentlyAddedList;

  /// The rows by the kind of their list.
  Map<MediaKind, List<RecentlyAddedRow<LibraryRow>>> get lists =>
      switch (content) {
        RecentlyAddedOverview(
          :final artists,
          :final albums,
          :final singles,
          :final tracks,
        ) =>
          {
            MediaKind.artists: artists,
            MediaKind.albums: albums,
            MediaKind.singles: singles,
            MediaKind.tracks: tracks,
          },
        RecentlyAddedList(:final kind, :final rows) => {kind: rows},
      };

  /// What the rows are called by the kind of their list.
  Map<MediaKind, List<String>> get namesByKind => {
    for (final MapEntry(key: kind, value: rows) in lists.entries)
      kind: [for (final row in rows) row.row.name],
  };

  /// What all rows are called, in their order.
  List<String> get names => [for (final names in namesByKind.values) ...names];

  /// The row called [name] in the list of [kind].
  RecentlyAddedRow<LibraryRow> row(MediaKind kind, String name) =>
      lists[kind]!.singleWhere((row) => row.row.name == name);

  /// The id the commands take for the row called [name] in the list of [kind].
  String id(MediaKind kind, String name) => row(kind, name).row.id;

  /// Whether everything the library knows of the rows and the lists is there.
  bool get isRead =>
      status == const ReadyStatus() &&
      count != null &&
      (canPlay || playOffReason != null) &&
      lists.values
          .expand((rows) => rows)
          .every(
            (row) => switch (row.row) {
              LibraryCollectionRow(:final savedCounts) => savedCounts != null,
              LibraryTrackRow() => true,
            },
          );
}

String _describe(RecentlyAddedState? state) => state == null
    ? 'nothing'
    : '${state.tab?.name ?? 'all'}, downloaded only: '
          '${state.isDownloadedOnly}, ${state.count} rows, ${state.status}, '
          'then ${state.moreStatus}, can play: ${state.canPlay} '
          '(${state.playOffReason}), busy: ${state.isBusy}, '
          '${state.syncLine}, first rows ${state.names.take(25)}';
