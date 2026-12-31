import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';

import '../../helpers/activity_fakes.dart' show testValue;
import '../../helpers/library_row_name.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/steered_library_harness.dart';
import '../../repositories/catalog_seed.dart';
import '../settings/settings_harness.dart' show HeldSettings;

/// How many artists [LibraryPageHarness.create] adds with `hasMany`: more than
/// two pages of rows.
const manyCount = 150;

/// The Library page over a small library, whose ids sort the other way round
/// than the names:
///
/// | artist | album              | tracks                       | added |
/// | Ann 4  | Moth 23, 1999      | m2 'Dust', m1 'Ember'        | 400   |
/// | Bo 3   | Zinc 21, 1990      | z1 'Glow'                    | 500   |
/// |        | single grouping 12 | s2 'Beam', of unknown length | 300   |
/// | Cy 2   | Air 22, 1980       | a1 'Fog'                     | 200   |
/// | Di 1   | single grouping 11 | s3 'Coral'                   | 600   |
///
/// 'Ember' was played last and 'Fog' before it; nothing else was ever played.
/// Every track is FLAC and, but for 'Beam', 180 seconds long. The size of the
/// file on the server is unknown for 'Fog'. Downloads are set to 192 kbps, and
/// the server converts.
class LibraryPageHarness extends SteeredLibraryHarness {
  LibraryPageHarness._({
    required super.offline,
    required Set<String> onDevice,
    required bool isEmpty,
    required bool hasSynced,
    required bool hasMany,
    required super.codecs,
  }) : _onDevice = onDevice,
       _isEmpty = isEmpty,
       _hasSynced = hasSynced,
       _hasMany = hasMany;

  /// Not listened to yet. The tracks [onDevice] are downloaded. With [hasMany]
  /// there are [manyCount] more artists, 'Many 001' and so on, each with one
  /// downloaded single. Without [hasSynced] no complete sync has ended on the
  /// device.
  static Future<LibraryPageHarness> create({
    bool offline = false,
    Set<String> onDevice = const {'m2'},
    bool isEmpty = false,
    bool hasSynced = true,
    bool hasMany = false,
    CodecSupport codecs = const CodecSupport.unknown(),
  }) async {
    final harness = LibraryPageHarness._(
      offline: offline,
      onDevice: onDevice,
      isEmpty: isEmpty,
      hasSynced: hasSynced,
      hasMany: hasMany,
      codecs: codecs,
    );
    await harness.start();
    return harness;
  }

  final Set<String> _onDevice;
  final bool _isEmpty;
  final bool _hasSynced;
  final bool _hasMany;
  final _offersConvert = testValue(true);
  final settings = HeldSettings(
    const AppSettings().withValue(Setting.downloadQuality, '192'),
  );
  ProviderSubscription<LibraryState>? _page;

  /// Every state the page was in while it was listened to, oldest first.
  final states = <LibraryState>[];

  @override
  List<Override> get overrides => [
    ...super.overrides,
    settingsProvider.overrideWith(() => settings),
    conversionAvailableProvider.overrideWith(
      (ref, _) => ref.watch(_offersConvert),
    ),
  ];

  /// Sets downloads to [quality].
  Future<void> setDownloadQuality(String quality) async {
    await container.read(settingsProvider.future);
    final set = settings.set(Setting.downloadQuality, quality);
    settings.writes.last.succeed();
    await set;
  }

  /// Whether the server converts for this device.
  set offersConvert(bool value) =>
      container.read(_offersConvert.notifier).set(value);

  @override
  Future<void> seed(CatalogSeed seed) async {
    if (_hasSynced) await recordCompleteSync();
    if (_isEmpty) return;
    for (final (id, name) in [(4, 'Ann'), (3, 'Bo'), (2, 'Cy'), (1, 'Di')]) {
      await seed.artist(id, name);
    }
    for (final (id, artist, name, year) in [
      (23, 4, 'Moth', 1999),
      (22, 2, 'Air', 1980),
      (21, 3, 'Zinc', 1990),
    ]) {
      await seed.album(id, artistId: artist, name: name, year: year);
    }
    await seed.album(12, artistId: 3, single: true);
    await seed.album(11, artistId: 1, single: true);
    await _tracks(seed);
    await seed.play('m1', seconds: 180, at: 900);
    await seed.play('a1', seconds: 180, at: 800);
    if (_hasMany) await _seedMany();
    await db.rebuildFtsIndexes();
  }

  Future<void> _tracks(CatalogSeed seed) async {
    for (final (uuid, title, artist, album, number, added, size) in const [
      ('m2', 'Dust', (4, 'Ann'), (23, 'Moth'), 1, 400, 30000000),
      ('m1', 'Ember', (4, 'Ann'), (23, 'Moth'), 2, 400, 20000000),
      ('z1', 'Glow', (3, 'Bo'), (21, 'Zinc'), 1, 500, 41000000),
      ('a1', 'Fog', (2, 'Cy'), (22, 'Air'), 1, 200, null),
      ('s2', 'Beam', (3, 'Bo'), (12, null), 1, 300, 12000000),
      ('s3', 'Coral', (1, 'Di'), (11, null), 1, 600, 7000000),
    ]) {
      await seed.track(
        uuid,
        title: title,
        artistId: artist.$1,
        artistName: artist.$2,
        albumId: album.$1,
        albumName: album.$2,
        trackNumber: number,
        createdAt: added,
        year: album.$1 == 23 ? 1999 : null,
        art: uuid == 'm2' ? 31 : null,
        codec: 'flac',
        masterSize: size,
        downloaded: _onDevice.contains(uuid),
        quality: _onDevice.contains(uuid) ? '320' : null,
        unknown: {if (album.$2 == null) 'album', if (uuid == 's2') 'duration'},
      );
    }
  }

  Future<void> _seedMany() => seedLibrary(db, [
    for (var n = 1; n <= manyCount; n++)
      SeedTrack(
        uuid: 'many-${manyCount - n}',
        title: 'Take ${'$n'.padLeft(3, '0')}',
        artistId: 1000 + manyCount - n,
        artist: 'Many ${'$n'.padLeft(3, '0')}',
        albumId: 2000 + manyCount - n,
        albumIsSingles: true,
        downloaded: true,
      ),
  ]);

  /// A sync finds the server restored from a backup and refuses it.
  Future<void> findServerRestored() async {
    final binding = container.read(serverBindingRepositoryProvider);
    await binding.clearCatalogReconciled(
      (await binding.current())!.localBindingId,
    );
    sync.set(const TrackSyncState(library: ServerRestoredLine()));
  }

  /// A sync that still runs brings the track 'm3' of Moth, the oldest of all.
  Future<void> addToMoth() => db.transaction(() async {
    await CatalogSeed(db).track(
      'm3',
      title: 'Haze',
      artistId: 4,
      artistName: 'Ann',
      albumId: 23,
      albumName: 'Moth',
      trackNumber: 3,
      createdAt: 1,
    );
    await db.rebuildFtsIndexes();
  });

  /// A sync that still runs brings the artist Eve (5) with the album Dawn (24)
  /// and its track 'e1'.
  Future<void> addEve() async {
    final seed = CatalogSeed(db);
    await seed.artist(5, 'Eve');
    await seed.album(24, artistId: 5, name: 'Dawn');
    await seed.track('e1', artistId: 5, albumId: 24);
  }

  /// A sync changes what the library says of the album [id].
  Future<void> writeAlbum(int id, AlbumsCompanion change) => (db.update(
    db.albums,
  )..where((album) => album.id.equals(id))).write(change);

  Future<void> retitle(String uuid, String? title) =>
      writeMetadata(uuid, TrackmetadataCompanion(title: Value(title)));

  /// Listens to the page, as its view does until [leave].
  LibraryState listen() => (_page ??= container.listen(
    libraryStateProvider,
    (_, state) => states.add(state),
    fireImmediately: true,
  )).read();

  /// Another tab of the app is shown.
  void leave() {
    _page!.close();
    _page = null;
  }

  /// Listens to the page until it shows all that the library knows of its
  /// first rows on [tab].
  Future<LibraryState> open([MediaKind tab = MediaKind.artists]) async {
    listen();
    return show(tab);
  }

  /// Presses [tab] and waits until all that the library knows of its first
  /// rows is there.
  Future<LibraryState> show(MediaKind tab) {
    if (state.tab != tab) commands.pressTab(tab);
    return shows((state) => state.tab == tab && state.isRead);
  }

  /// Picks the rows [names] of [tab], or takes those picks back.
  Future<void> pick(MediaKind tab, List<String> names) async {
    await show(tab);
    for (final name in names) {
      commands.tapRow(id(name));
    }
  }

  LibraryState get state => container.read(libraryStateProvider);

  LibraryCommands get commands => container.read(libraryCommandsProvider);

  /// The id that the commands take for the shown row called [name].
  String id(String name) => state.row(name).id;

  /// The first state of the page that [matches]. Fails with the last state when
  /// none does, and at once when the page cannot be built.
  Future<LibraryState> shows(bool Function(LibraryState state) matches) =>
      firstState(libraryStateProvider, matches, describe: _describe);

  /// Waits until the page has read a list with the rows called [names].
  Future<LibraryState> showsRows(List<String> names) => shows(
    (state) =>
        state.status == const ReadyStatus() &&
        state.names.join('|') == names.join('|'),
  );

  /// Presses what starts an action, and waits until that has ended.
  Future<void> run(void Function(LibraryCommands commands) press) async {
    final before = actions.calls.length;
    press(commands);
    await turnsUntil(
      () =>
          actions.calls.length > before &&
          !state.isBusy &&
          state.shuffleLibrary?.isBusy != true,
      reason: 'an action after ${actions.calls}',
    );
  }

  List<String> get toasts => [
    for (final ToastMessage(:message) in queuedToasts(container)) message,
  ];
}

extension LibraryRows on LibraryState {
  bool get isSelecting => mode is SelectMode;

  /// What the rows are called, in their order.
  List<String> get names => [for (final row in rows) row.name];

  LibraryRow? rowOrNull(String name) =>
      rows.where((row) => row.name == name).firstOrNull;

  LibraryRow row(String name) => rowOrNull(name)!;

  LibraryCollectionRow collection(String name) =>
      row(name) as LibraryCollectionRow;

  /// What the rows that are marked as playing are called.
  List<String> get playing => [
    for (final row in rows)
      if (row.isPlaying) row.name,
  ];

  /// Whether everything the library knows of the rows and the list is there.
  bool get isRead =>
      status == const ReadyStatus() &&
      counts.length == MediaKind.values.length &&
      shuffleLibrary != null &&
      (canPlay || playOffReason != null) &&
      rows.every(
        (row) => switch (row) {
          LibraryArtistRow(:final facts, :final savedCounts) =>
            facts != null && savedCounts != null,
          LibraryAlbumRow(:final savedCounts) => savedCounts != null,
          LibraryTrackRow() => true,
        },
      );
}

String _describe(LibraryState? state) => state == null
    ? 'nothing'
    : '${state.tab.name} by ${state.sort.name}, "${state.searchText}", '
          'downloaded only: ${state.isDownloadedOnly}, ${state.counts}, '
          '${state.status}, ${state.rows.length} rows, then '
          '${state.moreStatus}, can play: ${state.canPlay} '
          '(${state.playOffReason}), busy: ${state.isBusy}, '
          '${state.shuffleLibrary?.label}, ${state.syncLine}, first rows '
          '${[for (final row in state.rows.take(6)) row.fields]}';
