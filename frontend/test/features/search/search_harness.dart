import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/search/search_viewmodel.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';

import '../../helpers/library_row_name.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/steered_library_harness.dart';
import '../../repositories/catalog_seed.dart';

/// How many tracks [SearchHarness.create] adds with `hasMany`: more than two
/// pages of rows. The odd ones are downloaded.
const manyCount = 120;

/// The See all page of [kind] for [text].
SearchSeeAllPage seeAll(
  MediaKind kind, {
  String text = 'moth',
  bool downloadedOnly = false,
  bool isFilteredByOffline = false,
}) => (
  search: SearchSeeAll(kind, query: text),
  downloadedOnly: downloadedOnly,
  isFilteredByOffline: isFilteredByOffline,
);

/// The Search page and its See all pages over a small library. The artist Ann
/// and her album have the same id:
///
/// | artist       | album              | tracks                        |
/// | Ann 9        | Moth 9, 1999       | m1 'Moth Light', m2 'Dust'    |
/// | Moth Choir 8 | Air 7              | a1 'Fog'                      |
/// | Bo 6         | single grouping 16 | s1 'Little Moth'              |
/// | Cy 5         | Zinc 4             | z1 'Glow'                     |
class SearchHarness extends SteeredLibraryHarness {
  SearchHarness._({
    required super.offline,
    required Set<String> onDevice,
    required bool isEmpty,
    required bool hasSynced,
    required bool hasMany,
    required Future<void> Function(CatalogSeed seed)? more,
  }) : _onDevice = onDevice,
       _isEmpty = isEmpty,
       _hasSynced = hasSynced,
       _hasMany = hasMany,
       _more = more,
       super(codecs: const CodecSupport.unknown());

  /// Nothing is listened to yet. The tracks [onDevice] are downloaded. With
  /// [hasMany] the artist Gil has the album Hive of [manyCount] tracks, 'Swarm
  /// 001' and so on. [more] adds to the library. Without [hasSynced] no
  /// complete sync has ended on the device.
  static Future<SearchHarness> create({
    bool offline = false,
    Set<String> onDevice = const {'m1'},
    bool isEmpty = false,
    bool hasSynced = true,
    bool hasMany = false,
    Future<void> Function(CatalogSeed seed)? more,
  }) async {
    final harness = SearchHarness._(
      offline: offline,
      onDevice: onDevice,
      isEmpty: isEmpty,
      hasSynced: hasSynced,
      hasMany: hasMany,
      more: more,
    );
    await harness.start();
    return harness;
  }

  final Set<String> _onDevice;
  final bool _isEmpty;
  final bool _hasSynced;

  @override
  List<Override> get overrides => [
    ...super.overrides,
    libraryCatalogSyncedProvider.overrideWith((ref) => _hasSynced),
  ];

  /// The sentences of the toasts, in their order.
  List<String> get toasts => [
    for (final queued in container.read(effectsQueueProvider))
      if (queued.effect case ToastEffect(:final toast)) toast.message,
  ];
  final bool _hasMany;
  final Future<void> Function(CatalogSeed seed)? _more;
  final _pages = <SearchSeeAllPage, ProviderSubscription<SearchSeeAllState>>{};
  ProviderSubscription<SearchState>? _search;

  /// Every state the Search page was in while it was listened to, oldest first.
  final states = <SearchState>[];

  @override
  Future<void> seed(CatalogSeed seed) async {
    if (_isEmpty) return;
    for (final (id, name) in [
      (9, 'Ann'),
      (8, 'Moth Choir'),
      (6, 'Bo'),
      (5, 'Cy'),
    ]) {
      await seed.artist(id, name);
    }
    await seed.album(9, artistId: 9, name: 'Moth', year: 1999);
    await seed.album(7, artistId: 8, name: 'Air');
    await seed.album(4, artistId: 5, name: 'Zinc');
    await seed.album(16, artistId: 6, single: true);
    for (final (uuid, title, artist, album) in const [
      ('m2', 'Dust', (9, 'Ann'), (9, 'Moth')),
      ('m1', 'Moth Light', (9, 'Ann'), (9, 'Moth')),
      ('a1', 'Fog', (8, 'Moth Choir'), (7, 'Air')),
      ('s1', 'Little Moth', (6, 'Bo'), (16, null)),
      ('z1', 'Glow', (5, 'Cy'), (4, 'Zinc')),
    ]) {
      await seed.track(
        uuid,
        title: title,
        artistId: artist.$1,
        artistName: artist.$2,
        albumId: album.$1,
        albumName: album.$2,
        unknown: {if (album.$2 == null) 'album'},
        downloaded: _onDevice.contains(uuid),
      );
    }
    if (_hasMany) await _seedMany();
    await _more?.call(seed);
    await db.rebuildFtsIndexes();
  }

  Future<void> _seedMany() => seedLibrary(db, [
    for (var n = 1; n <= manyCount; n++)
      SeedTrack(
        uuid: 'many-$n',
        title: 'Swarm ${'$n'.padLeft(3, '0')}',
        artistId: 100,
        artist: 'Gil',
        albumId: 100,
        album: 'Hive',
        downloaded: n.isOdd,
      ),
  ]);

  Future<void> retitle(String uuid, String? title) =>
      writeMetadata(uuid, TrackmetadataCompanion(title: Value(title)));

  /// Listens to the Search page, as its view does until [leave].
  SearchState listen() => (_search ??= container.listen(
    searchStateProvider,
    (_, state) => states.add(state),
    fireImmediately: true,
  )).read();

  /// Another tab of the app is shown.
  void leave() {
    _search!.close();
    _search = null;
  }

  /// Searches for [text], and waits until all that the library knows of it is
  /// there.
  Future<SearchState> search(String text) {
    listen();
    commands.submitSearchText(text);
    return shows((state) => state.searchText == text && state.isRead);
  }

  SearchState get state => container.read(searchStateProvider);

  SearchCommands get commands => container.read(searchCommandsProvider);

  /// The first state of the Search page that [matches].
  Future<SearchState> shows(bool Function(SearchState state) matches) =>
      container.shows(searchStateProvider, matches, describe: _describe);

  /// Listens to [page], as its view does until [leavePage].
  SearchSeeAllState listenTo(SearchSeeAllPage page) =>
      (_pages[page] ??= container.listen(
        searchSeeAllStateProvider(page),
        (_, _) {},
      )).read();

  void leavePage(SearchSeeAllPage page) => _pages.remove(page)!.close();

  /// Listens to [page] until all that the library knows of its first rows is
  /// there.
  Future<SearchSeeAllState> open(SearchSeeAllPage page) {
    listenTo(page);
    return pageShows(page, (state) => state.isRead);
  }

  SearchSeeAllState page(SearchSeeAllPage page) =>
      container.read(searchSeeAllStateProvider(page));

  SearchSeeAllCommands on(SearchSeeAllPage page) =>
      container.read(searchSeeAllCommandsProvider(page));

  /// The first state of [page] that [matches].
  Future<SearchSeeAllState> pageShows(
    SearchSeeAllPage page,
    bool Function(SearchSeeAllState state) matches,
  ) => container.shows(
    searchSeeAllStateProvider(page),
    matches,
    describe: _describePage,
  );

  /// Runs [press], which starts an action, and waits until that was asked for
  /// and has ended.
  Future<void> run(void Function() press) async {
    final before = actions.calls.length;
    press();
    await turnsUntil(
      () =>
          actions.calls.length > before &&
          !state.isBusy &&
          _pages.values.every((page) => !page.read().isBusy),
      reason: 'an action after ${actions.calls}',
    );
  }
}

extension SearchRowName on SearchRow {
  String get name => row.name;
}

extension FoundRows on SearchState {
  SearchSection section(MediaKind kind) =>
      sections.singleWhere((section) => section.kind == kind);

  /// What the rows of the section of [kind] are called; null without it.
  List<String>? names(MediaKind kind) => sections
      .where((section) => section.kind == kind)
      .firstOrNull
      ?.rows
      .map((row) => row.name)
      .toList();

  SearchRow row(MediaKind kind, String name) =>
      section(kind).rows.singleWhere((row) => row.name == name);

  Map<MediaKind, int?> get counts => {
    for (final section in sections) section.kind: section.count,
  };

  /// Whether everything the library knows of what was found is there.
  bool get isRead =>
      status is! LoadingStatus &&
      sections.length == MediaKind.values.length &&
      sections.every(
        (section) =>
            section.count != null &&
            section.rows.length >= (section.count! > 0 ? 1 : 0) &&
            section.rows.every(_isKnown),
      );
}

extension SeeAllRows on SearchSeeAllState {
  List<String> get names => [for (final row in rows) row.name];

  bool get isRead =>
      status is! LoadingStatus &&
      count != null &&
      (canPlay || playOffReason != null || count == 0) &&
      rows.every(_isKnown);
}

bool _isKnown(SearchRow found) => switch (found.row) {
  LibraryArtistRow(:final facts, :final savedCounts) =>
    facts != null && savedCounts != null,
  LibraryAlbumRow(:final savedCounts) => savedCounts != null,
  LibraryTrackRow() => true,
};

String _describe(SearchState? state) => state == null
    ? 'nothing'
    : '"${state.searchText}", downloaded only: ${state.isDownloadedOnly}, '
          '${state.status}, ${state.counts}, '
          '${[for (final kind in MediaKind.values) state.names(kind)]}, '
          '${state.moreStatus}, busy: ${state.isBusy}, ${state.syncLine}';

String _describePage(SearchSeeAllState? state) => state == null
    ? 'nothing'
    : '${state.kind.name} for "${state.searchText}", downloaded only: '
          '${state.isDownloadedOnly}, ${state.status}, ${state.count}, '
          '${state.rows.length} rows from ${state.names.take(6)}, then '
          '${state.moreStatus}, can play: ${state.canPlay} '
          '(${state.playOffReason}), busy: ${state.isBusy}';
