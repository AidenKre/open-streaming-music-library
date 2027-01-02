import 'package:frontend/features/home/home_viewmodel.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/library_tools.dart';
import 'package:riverpod/misc.dart' show Override;

import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/steered_library_harness.dart';
import '../../repositories/catalog_seed.dart';
import '../recently_played/fake_recently_played_commands.dart';
import '../suggestions/fake_suggestions_commands.dart';
import 'fake_recently_added_commands.dart';

/// Not in the order of the tools, so that a list made anew would differ.
const shortcuts = [
  HomeShortcut(label: 'Listening stats', count: null, destination: OpenStats()),
  HomeShortcut(
    label: 'Downloaded',
    count: 2,
    destination: OpenLibrary(downloadedOnly: true),
  ),
  HomeShortcut(label: 'Uploads', count: 4, destination: OpenUploads()),
];

/// The query of every track, which the track number of Home comes from.
bool isEveryTrack(ListQuery query) =>
    query == ListQuery(kind: MediaKind.tracks);

/// Home over a library of one album with two tracks and a single grouping
/// with one, with its sections faked.
class HomeHarness extends SteeredLibraryHarness {
  HomeHarness._({
    required super.offline,
    required bool isEmpty,
    required bool hasSynced,
    required Set<String> onDevice,
  }) : _isEmpty = isEmpty,
       _hasSynced = hasSynced,
       _onDevice = onDevice,
       super(codecs: const CodecSupport.unknown());

  static Future<HomeHarness> create({
    bool offline = false,
    bool isEmpty = false,
    bool hasSynced = true,
    Set<String> onDevice = const {'b'},
  }) async {
    final harness = HomeHarness._(
      offline: offline,
      isEmpty: isEmpty,
      hasSynced: hasSynced,
      onDevice: onDevice,
    );
    await harness.start();
    harness.container.listen(homeStateProvider, (_, _) {});
    return harness;
  }

  final bool _isEmpty;
  final bool _hasSynced;
  final Set<String> _onDevice;

  /// What the refresh asked of the sections, in order.
  final refreshed = <String>[];
  late final played = _Played(refreshed);
  final added = FakeRecentlyAddedCommands();
  late final suggested = _Suggested(refreshed);

  @override
  List<Override> get overrides => [
    ...super.overrides,
    recentlyPlayedCommandsProvider(
      const RecentlyPlayedOnHome(),
    ).overrideWithValue(played),
    recentlyAddedSectionCommandsProvider.overrideWithValue(added),
    suggestionsCommandsProvider.overrideWithValue(suggested),
    homeShortcutsProvider.overrideWithValue(shortcuts),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    if (_hasSynced) await seedTestBinding(db, reconciled: true);
    if (!_isEmpty) await seedAll();
  }

  /// A sync brings the whole library.
  Future<void> seedAll() async {
    final seed = CatalogSeed(db);
    await seed.artist(1, 'Ann');
    await seed.album(10, artistId: 1, name: 'Cove');
    await seed.album(11, artistId: 1, single: true);
    for (final (uuid, album) in const [('a', 10), ('b', 10), ('c', 11)]) {
      await addTrack(uuid, albumId: album);
    }
  }

  /// A sync brings a track of Ann.
  Future<void> addTrack(String uuid, {int albumId = 10}) =>
      CatalogSeed(db).track(
        uuid,
        artistId: 1,
        albumId: albumId,
        downloaded: _onDevice.contains(uuid),
      );

  HomeState get state => container.read(homeStateProvider);

  HomeCommands get commands => container.read(homeCommandsProvider);

  Future<HomeState> shows(bool Function(HomeState state) matches) =>
      container.shows(
        homeStateProvider,
        matches,
        describe: (state) =>
            '${state?.status}, downloaded only: ${state?.isDownloadedOnly}, '
            '${state?.trackCount} tracks, ${state?.albumCount} albums, '
            '${state?.shuffleLibrary}, ${state?.syncLine}',
      );

  /// Waits until [calls] has [length] entries.
  Future<void> reaches(List<String> calls, int length) => turnsUntil(
    () => calls.length >= length,
    reason: '$length calls, not only $calls',
  );
}

class _Played extends FakeRecentlyPlayedCommands {
  _Played(this._refreshed);

  final List<String> _refreshed;

  @override
  void takeSnapshot() {
    super.takeSnapshot();
    _refreshed.add('snapshot');
  }
}

class _Suggested extends FakeSuggestionsCommands {
  _Suggested(this._refreshed);

  final List<String> _refreshed;

  @override
  void takeNewPicks() {
    super.takeNewPicks();
    _refreshed.add('new picks');
  }
}
