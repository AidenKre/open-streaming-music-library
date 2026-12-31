import 'dart:async';

import 'package:drift/drift.dart' show BooleanExpressionOperators, Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/fake_audio_focus.dart' show FakeTimers;
import '../../helpers/fake_clock.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/steered_library_harness.dart';
import '../../helpers/steered_snapshots.dart';
import '../../repositories/catalog_seed.dart';
import '../artist/artist_harness.dart' show namesOf;

const home = RecentlyPlayedOnHome();
const underSearch = RecentlyPlayedUnderSearch();
const overview = RecentlyPlayedOverview();
const allTracks = RecentlyPlayedFullList(MediaKind.tracks);

/// Everything that was played, by kind, the last played first.
const played = {
  MediaKind.artists: ['Delta', 'Foxtrot', 'Bravo', 'Golf', 'Charlie', 'Echo'],
  MediaKind.albums: ['Sand', 'Olive', 'Umber', 'Plum', 'Teal', 'Rust'],
  MediaKind.singles: ['Jade', 'Glow', 'Kite', 'Fern', 'Ivy', 'Hail'],
  MediaKind.tracks: [
    ...['Yarrow', 'Jade', 'Reed', 'Glow', 'Kite', 'Zephyr', 'Fern', 'Wren'],
    ...['Ivy', 'Hail'],
  ],
};

/// What of [played] is on the device, or has something that is.
const playedOnDevice = {
  MediaKind.artists: ['Bravo', 'Charlie', 'Echo'],
  MediaKind.albums: ['Sand', 'Olive'],
  MediaKind.singles: ['Glow'],
  MediaKind.tracks: ['Glow', 'Wren'],
};

/// How many tracks [RecentlyPlayedHarness.seedLongHistory] adds: more than two
/// pages of rows.
const longCount = 130;

/// The names of all tracks after [RecentlyPlayedHarness.seedLongHistory].
final longNames = [
  ...played[MediaKind.tracks]!,
  for (var n = 0; n < longCount; n++) 'Part $n',
];

/// The lists of what was played, of six artists. The artist n has the album n
/// with the track a(n) and the single s(n):
///
/// | n | artist  | album | a(n)     | s(n)   |
/// | 1 | Golf    | Umber | 'Zephyr' | 'Kite' |
/// | 2 | Foxtrot | Teal  | 'Yarrow' | 'Jade' |
/// | 3 | Echo    | Sand  | 'Wren'   | 'Ivy'  |
/// | 4 | Delta   | Rust  | 'Vine'   | 'Hail' |
/// | 5 | Charlie | Plum  | 'Reed'   | 'Glow' |
/// | 6 | Bravo   | Olive | 'Quill'  | 'Fern' |
///
/// It is Wednesday 17 June 2026, 15:30 on the device, in whatever zone that is.
class RecentlyPlayedHarness extends SteeredLibraryHarness {
  RecentlyPlayedHarness._({
    required super.offline,
    required Set<String> onDevice,
    required bool hasHistory,
    required bool hasSyncedLibrary,
    required this.clock,
    required Future<void>? syncTimesGate,
  }) : _syncTimesGate = syncTimesGate,
       _onDevice = onDevice,
       _hasHistory = hasHistory,
       _hasSyncedLibrary = hasSyncedLibrary,
       super(codecs: const CodecSupport.unknown());

  /// Not listened to yet. The tracks [onDevice] are downloaded. No sync is
  /// known to have ended on this device; with a [syncTimesGate] that is not
  /// known before it completes.
  static Future<RecentlyPlayedHarness> create({
    bool offline = false,
    Set<String> onDevice = const {'a3', 's5', 'a6'},
    bool hasHistory = true,
    bool hasSyncedLibrary = true,
    FakeClock? clock,
    Future<void>? syncTimesGate,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final harness = RecentlyPlayedHarness._(
      offline: offline,
      onDevice: onDevice,
      hasHistory: hasHistory,
      hasSyncedLibrary: hasSyncedLibrary,
      clock: clock ?? clockAtStart(),
      syncTimesGate: syncTimesGate,
    );
    await harness.start();
    return harness;
  }

  static FakeClock clockAtStart() =>
      FakeClock(startUtcMs: _at(2026, 6, 17, 15, 30));

  final Set<String> _onDevice;
  final bool _hasHistory;
  final bool _hasSyncedLibrary;
  final Future<void>? _syncTimesGate;
  final FakeClock clock;
  late final snapshots = SteeredSnapshots(db, clock: clock);
  late final CatalogSeed _seed;
  late final String _binding;

  /// How often a pass of the history sync began.
  int historyPasses = 0;

  /// What every pass waits for before it ends with [historyEnd].
  Future<void>? historyGate;
  PassOutcome historyEnd = const PassDone();
  final _views =
      <RecentlyPlayedPlace, ProviderSubscription<RecentlyPlayedState>>{};

  @override
  List<Override> get overrides => [
    ...super.overrides,
    clockProvider.overrideWithValue(clock),
    if (_syncTimesGate case final gate?)
      lastSyncsProvider.overrideWithBuild((_, _) async {
        await gate;
        return LastSyncs();
      }),
    historySnapshotServiceProvider.overrideWithValue(snapshots),
    historyRunnerProvider.overrideWithValue(
      SingleFlightRunner(
        name: 'history',
        pass: (_) async {
          historyPasses++;
          await historyGate;
          return historyEnd;
        },
        backoff: BackoffSchedule(),
        timer: FakeTimers().create,
      ),
    ),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    _seed = seed;
    _binding = await seedTestBinding(db, reconciled: _hasSyncedLibrary);
    for (final (n, artist, album, track, single) in const [
      (1, 'Golf', 'Umber', 'Zephyr', 'Kite'),
      (2, 'Foxtrot', 'Teal', 'Yarrow', 'Jade'),
      (3, 'Echo', 'Sand', 'Wren', 'Ivy'),
      (4, 'Delta', 'Rust', 'Vine', 'Hail'),
      (5, 'Charlie', 'Plum', 'Reed', 'Glow'),
      (6, 'Bravo', 'Olive', 'Quill', 'Fern'),
    ]) {
      await seed.artist(n, artist);
      await seed.album(n, artistId: n, name: album);
      await seed.album(100 + n, artistId: n, single: true);
      for (final (uuid, title, albumId) in [
        ('a$n', track, n),
        ('s$n', single, 100 + n),
      ]) {
        await seed.track(
          uuid,
          title: title,
          artistId: n,
          albumId: albumId,
          downloaded: _onDevice.contains(uuid),
        );
      }
    }
    if (_hasHistory) await seedHistory();
  }

  /// Everything of [played] was played.
  Future<void> seedHistory() async {
    for (final (index, id) in const [3, 5, 1, 6, 2, 4].indexed) {
      await _tap(MediaKind.artists, '$id', _at(2026, 6, 1, index));
    }
    for (final (index, id) in const [4, 2, 5, 1, 6, 3].indexed) {
      await _tap(MediaKind.albums, '$id', _at(2026, 6, 2, index));
    }
    for (final (uuid, at) in [
      ('s4', _at(2025, 3, 1)),
      ('s3', _at(2025, 4, 1)),
      ('a3', _at(2025, 12, 24)),
      ('s6', _at(2026, 4, 3)),
      ('a1', _at(2026, 5, 20)),
      ('s1', _at(2026, 6, 8)),
      ('s5', _at(2026, 6, 14, 9)),
      ('a5', _at(2026, 6, 16, 23, 59)),
      ('s2', _at(2026, 6, 17)),
      ('a2', _at(2026, 6, 17, 14, 5)),
    ]) {
      await _tap(MediaKind.tracks, uuid, at);
    }
    // Nine plays of Foxtrot and one of Bravo; that of Charlie is too short to
    // be one.
    for (var n = 0; n < 9; n++) {
      await _seed.play(n < 5 ? 'a2' : 's2', seconds: 100, at: 1000 + n);
    }
    await _seed.play('s6', seconds: 100);
    await _seed.play('s5', seconds: 5);
  }

  /// Adds [longCount] tracks of Golf's album to what was played, before all
  /// else, 'Part 0' the last of them. Their ids sort the other way round.
  Future<void> seedLongHistory() => db.transaction(() async {
    for (var n = 0; n < longCount; n++) {
      final uuid = longId(n);
      await _seed.track(uuid, title: 'Part $n', artistId: 1, albumId: 1);
      await _tap(MediaKind.tracks, uuid, _at(2024, 1, 1) - n * 60000);
    }
  });

  static String longId(int n) => 'n-${longCount - n}';

  static int _at(int year, int month, int day, [int hour = 0, int min = 0]) =>
      DateTime(year, month, day, hour, min).millisecondsSinceEpoch;

  Future<void> _tap(MediaKind kind, String id, int at) => _seed.click(
    switch (kind) {
      MediaKind.artists => 'artist',
      MediaKind.albums => 'album',
      MediaKind.singles || MediaKind.tracks => 'track',
    },
    kind == .artists || kind == .albums ? '$testInstanceId:$id' : id,
    at: at,
  );

  /// The user plays now what was played longest ago of every kind: Echo, Rust
  /// and the single Hail.
  Future<void> playLastOnes() async {
    await _tap(MediaKind.artists, '3', clock.nowUtcMs());
    await _tap(MediaKind.albums, '4', clock.nowUtcMs());
    await _tap(MediaKind.singles, 's4', clock.nowUtcMs());
  }

  /// The history sync, or that of the library, ends well a second later.
  Future<void> endsWell(SyncJob job) async {
    clock.advance(const Duration(seconds: 1));
    if (job == SyncJob.library) {
      final bindings = ServerBindingRepository(db);
      await bindings.runFenced(
        _binding,
        bindings.markCatalogReconciledInTransaction,
      );
    }
    await container.read(lastSyncsProvider.notifier).start(job).endedWell();
    await container.pump();
  }

  /// Both syncs that bring what was played have ended well.
  Future<void> endsBothSyncs() async {
    await endsWell(SyncJob.history);
    await endsWell(SyncJob.library);
  }

  /// The user plays the track [uuid] now.
  Future<void> playTrack(String uuid) =>
      _tap(MediaKind.tracks, uuid, clock.nowUtcMs());

  /// A sync corrects when the track [uuid] was played, to now. Every snapshot
  /// taken before has expired by that.
  Future<void> correctPlayOf(String uuid) =>
      (db.update(db.historyEvents)
            ..where((e) => e.entityRef.equals(uuid) & e.kind.equals('clicked')))
          .write(HistoryEventsCompanion(occurredAt: Value(clock.nowUtcMs())));

  Future<void> rename(String uuid, String title) =>
      writeMetadata(uuid, TrackmetadataCompanion(title: Value(title)));

  Future<void> renameAlbum(int id, String name) =>
      (db.update(db.albums)..where((album) => album.id.equals(id))).write(
        AlbumsCompanion(name: Value(name)),
      );

  /// The track [uuid] becomes the current one of the player.
  Future<void> makeCurrent(
    String uuid, {
    PlayerStatus status = PlayerStatus.playing,
  }) async => player.report(
    AudioState(
      playback: PlaybackSlice(
        currentTrack: (await track(uuid)).track,
        status: status,
      ),
    ),
  );

  NavigationCommands get navigation =>
      container.read(navigationCommandsProvider);

  /// Listens to [place], as its view does until [leave].
  RecentlyPlayedState listen(RecentlyPlayedPlace place) =>
      (_views[place] ??= container.listen(
        recentlyPlayedStateProvider(place),
        (_, _) {},
      )).read();

  void leave(RecentlyPlayedPlace place) => _views.remove(place)!.close();

  /// Opens [place], a page on top of the shown tab, until its lists are read.
  Future<RecentlyPlayedState> open(RecentlyPlayedPlace place) {
    if (place is RecentlyPlayedPagePlace) navigation.open(place.destination);
    listen(place);
    return showsRead(place);
  }

  /// Closes the page that was opened over the one in front before.
  void openAndCloseSettings() {
    navigation.open(const OpenSettings());
    closeTopPage(container);
  }

  Future<RecentlyPlayedState> showsRead(RecentlyPlayedPlace place) => shows(
    place,
    (state) => state.lists.every((list) => list.status is! LoadingStatus),
  );

  /// Waits until it is known that every row of [place] can play.
  Future<RecentlyPlayedState> showsPlayable(RecentlyPlayedPlace place) => shows(
    place,
    (state) => state.lists.every(
      (list) => list.rows.isNotEmpty && list.rows.every((r) => r.item.canPlay),
    ),
  );

  Future<RecentlyPlayedState> showsNames(
    RecentlyPlayedPlace place,
    MediaKind kind,
    List<String> names,
  ) => shows(place, (state) => '${state.names(kind)}' == '$names');

  /// Waits until each list of [place] starts with what [playLastOnes] played.
  Future<RecentlyPlayedState> showsLastOnes(RecentlyPlayedPlace place) => shows(
    place,
    (state) => state.lists.every(
      (list) =>
          list.names.firstOrNull ==
          switch (list.kind) {
            MediaKind.artists => 'Echo',
            MediaKind.albums => 'Rust',
            MediaKind.singles || MediaKind.tracks => 'Hail',
          },
    ),
  );

  /// The first state of [place] that [matches]. Fails with the last state when
  /// none does, and at once when it cannot be built.
  Future<RecentlyPlayedState> shows(
    RecentlyPlayedPlace place,
    bool Function(RecentlyPlayedState state) matches,
  ) => firstState(
    recentlyPlayedStateProvider(place),
    matches,
    describe: _describe,
  );

  /// Every state of [place] from now on, as it comes.
  List<RecentlyPlayedState> recordStates(RecentlyPlayedPlace place) {
    final states = <RecentlyPlayedState>[];
    container.listen(
      recentlyPlayedStateProvider(place),
      (_, state) => states.add(state),
    );
    return states;
  }

  /// Waits until it is known whether anything in the last snapshots of [place]
  /// can play, and the state has that.
  Future<void> knowsWhatPlays(RecentlyPlayedPlace place) async {
    await firstState(
      canPlayListProvider(
        RecentlyPlayedList([
          for (final kind in place.kinds) lastSnapshot(kind),
        ]),
      ),
      (canPlay) => canPlay != null,
      describe: (canPlay) => 'can play: $canPlay',
    );
    await container.pump();
  }

  RecentlyPlayedState state(RecentlyPlayedPlace place) =>
      container.read(recentlyPlayedStateProvider(place));

  RecentlyPlayedCommands commands(RecentlyPlayedPlace place) =>
      container.read(recentlyPlayedCommandsProvider(place));

  bool isKept(RecentlyPlayedPlace place) =>
      container.exists(recentlyPlayedStateProvider(place));

  /// Presses what starts an action, and waits until that has ended.
  Future<void> run(
    RecentlyPlayedPlace place,
    void Function(RecentlyPlayedCommands commands) press,
  ) async {
    final before = actions.calls.length;
    press(commands(place));
    await turnsUntil(
      () => actions.calls.length > before && !state(place).isBusy,
      reason: 'an action after ${actions.calls}',
    );
  }

  /// The snapshot of [kind] that was taken last.
  HistorySnapshotToken lastSnapshot(MediaKind kind) => snapshots.taken
      .lastWhere((token) => (token.filterKey as RecentsFilterKey).kind == kind);

  List<HistorySnapshotToken> get startedSnapshots =>
      (actions.lists.last as RecentlyPlayedList).snapshots;

  /// How often a sync was asked for.
  int get syncsAsked => session.syncs + sync.userSyncs.length;

  void holdSync() => session.syncGate = Completer();

  /// The sync that was asked for ends, with an error when one is given.
  void endSync([Object? error]) {
    void end<T>(Completer<T> out, T answer) {
      if (out.isCompleted) return;
      error == null ? out.complete(answer) : out.completeError(error);
    }

    if (session.syncs > 0) end(session.syncGate!, null);
    for (final out in sync.userSyncs) {
      end<SyncLine?>(out, const NoSyncLine());
    }
  }

  List<String> get toasts => [
    for (final toast in queuedToasts(container)) toast.message,
  ];
}

/// The filter key of one snapshot of every kind of [place].
List<RecentsFilterKey> snapshotOfEach(
  RecentlyPlayedPlace place, {
  bool downloadedOnly = false,
}) => [
  for (final kind in place.kinds) (downloadedOnly: downloadedOnly, kind: kind),
];

extension ShownNames on PlayedList {
  List<String> get names => namesOf([for (final row in rows) row.item]);
}

extension ShownLists on RecentlyPlayedState {
  PlayedList list(MediaKind kind) =>
      lists.singleWhere((list) => list.kind == kind);

  List<String> names(MediaKind kind) => list(kind).names;

  Map<MediaKind, List<String>> get allNames => {
    for (final list in lists) list.kind: list.names,
  };

  /// What the rows of [kind] say of the plays, by their name.
  Map<String, String?> details(MediaKind kind) => {
    for (final (index, row) in list(kind).rows.indexed)
      names(kind)[index]: row.detail,
  };
}

String _describe(RecentlyPlayedState? state) => state == null
    ? 'nothing'
    : 'downloaded only: ${state.isDownloadedOnly}, can play: ${state.canPlay} '
          '(${state.playOffReason}), busy: ${state.isBusy}, '
          '${state.lists.map(_describeList)}';

String _describeList(PlayedList list) =>
    '${list.kind.name} ${list.status} ${list.rows.length} rows '
    '${list.names.take(12)} then ${list.moreStatus}';
