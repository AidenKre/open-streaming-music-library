import 'dart:async';

import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_rank_pagers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/ranking_service.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/shown_states.dart';
import '../../repositories/catalog_seed.dart';
import 'stats_harness.dart';

export 'stats_harness.dart';

/// The periods that the tests open a ranking on.
final november = LocalMonthRange(2026, 11);
final october = LocalMonthRange(2026, 10);

/// The ranking pages over the library of [StatsHarness], and over [extra]
/// more tracks of Ann's album, 't00' and on.
class RankingHarness extends StatsHarness {
  RankingHarness._(
    super.listens,
    super.locale,
    super.clock,
    super.offline,
    this.extra,
  ) : super.over();

  /// It is Thursday 3 December 2026, 10:30.
  static Future<RankingHarness> create(
    List<Listen> listens, {
    bool offline = false,
    int extra = 0,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final harness = RankingHarness._(
      listens,
      mondayFirst,
      FakeClock(startUtcMs: winter(2026, 12, 3, 10, 30)),
      offline,
      extra,
    );
    await harness.start();
    return harness;
  }

  final int extra;

  /// The page that [open] opened.
  late OpenRanking page;

  /// Every state that page was in while it was drawn.
  final drawnStates = <RankingState>[];

  ProviderSubscription<RankingState>? _ranking;

  SteeredRankings get rankings =>
      container.read(rankingServiceProvider) as SteeredRankings;

  @override
  List<Override> get overrides => [
    ...super.overrides,
    downloadManagerProvider.overrideWithValue(FakeDownloadManager()),
    rankingServiceProvider.overrideWith(
      (ref) => SteeredRankings(
        ref.read(historySnapshotServiceProvider),
        ref.read(topTracksPagerProvider),
        ref.read(topArtistsPagerProvider),
        ref.read(topAlbumsPagerProvider),
      ),
    ),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    await super.seed(seed);
    for (var index = 0; index < extra; index++) {
      final uuid = extraTrack(index);
      await seed.track(
        uuid,
        title: 'Song $uuid',
        artistId: 4,
        artistName: 'Ann',
        albumId: 24,
        albumName: 'Moth',
      );
    }
  }

  RankingState get ranking => container.read(rankingStateProvider(page));

  RankingCommands get rankingCommands =>
      container.read(rankingCommandsProvider(page));

  /// Opens the ranking of [kind] in [range] and draws it.
  void pressRanking(ItemKind kind, [StatsRange? range]) {
    page = OpenRanking(kind, range ?? november);
    container.read(navigationCommandsProvider).open(page);
    drawRanking();
  }

  void drawRanking() => _ranking = container.listen(
    rankingStateProvider(page),
    (_, state) => drawnStates.add(state),
    fireImmediately: true,
  );

  void stopDrawingRanking() => _ranking!.close();

  /// Opens the ranking and waits for its first rows, or for it to say why
  /// there are none.
  Future<RankingState> openRanking(ItemKind kind, [StatsRange? range]) {
    pressRanking(kind, range);
    return showsRanking((state) => state.status is! LoadingStatus);
  }

  /// The same, once Play is on.
  Future<RankingState> openPlayable(ItemKind kind) {
    pressRanking(kind);
    return showsRanking((state) => state.canPlay);
  }

  Future<RankingState> showsRanking(
    bool Function(RankingState state) matches,
  ) => container.shows(
    rankingStateProvider(page),
    matches,
    describe: (state) => '${state?.fields}',
  );
}

String extraTrack(int index) => 't${'$index'.padLeft(2, '0')}';

/// The product's own rankings, which a test can hold up or have fail.
class SteeredRankings extends RankingService {
  SteeredRankings(super.snapshots, super.tracks, super.artists, super.albums);

  /// The first rows asked for, oldest first.
  final firsts = <(ItemKind, StatsRange)>[];

  /// How many rows each of those asked for.
  final firstLimits = <int>[];

  /// How often later rows were asked for.
  int pages = 0;

  /// Set to hold every answer up until the test completes its gate.
  bool holdsUp = false;
  final gates = <Completer<void>>[];

  /// Whether what is asked for from here on fails.
  bool fails = false;

  @override
  Future<(HistorySnapshotToken, RankingRows, int)> first(
    ItemKind kind,
    StatsRange range,
    int limit,
  ) {
    firsts.add((kind, range));
    firstLimits.add(limit);
    return _steered(() => super.first(kind, range, limit), fails: fails);
  }

  @override
  Future<RankingRows> page(
    ItemKind kind,
    HistorySnapshotToken token,
    Object? after,
    int limit,
  ) {
    pages++;
    return _steered(() => super.page(kind, token, after, limit), fails: fails);
  }

  Future<T> _steered<T>(
    Future<T> Function() read, {
    required bool fails,
  }) async {
    if (holdsUp) {
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    }
    if (fails) throw StateError('the history cannot be read');
    return read();
  }
}

extension ShownRanking on RankingState {
  List<String> get names => [for (final row in rows) row.name];

  RankingRow row(String name) => rows.singleWhere((row) => row.name == name);
}

extension RankingRowName on RankingRow {
  String get name => switch (item) {
    LibraryArtistRow(:final name) => name,
    LibraryAlbumRow(:final title) => title,
    LibraryTrackRow(:final title) => title,
  };
}
