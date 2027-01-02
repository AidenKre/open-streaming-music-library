import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/listening_stats_service.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_audio_focus.dart' show FakeTimers;
import '../../helpers/fake_clock.dart';
import '../../helpers/library_harness.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/test_zones.dart';
import '../../repositories/catalog_seed.dart';

export 'package:frontend/features/stats/stats_viewmodel.dart';

/// One listen that began at [at].
typedef Listen = ({int at, double seconds, String track, bool isPending});

Listen listen(
  int at, {
  double minutes = 10,
  String track = 'm1',
  bool isPending = false,
}) => (at: at, seconds: minutes * 60, track: track, isPending: isPending);

/// An instant of the wall clock in [pacificZone] in winter time.
int winter(int year, int month, int day, [int hour = 0, int minute = 0]) =>
    utcMs(year, month, day, hour + 8, minute);

/// The same in summer time.
int summer(int year, int month, int day, [int hour = 0, int minute = 0]) =>
    utcMs(year, month, day, hour + 7, minute);

const mondayFirst = 'de_DE';
const sundayFirst = 'en_US';

/// The statistics page over the product's own reads of a small library, whose
/// ids sort the other way round than the names, in [pacificZone]:
///
/// | artist | album   | track              |
/// | Ann 4  | Moth 24 | m1 'Ember'         |
/// | Bo 3   | Zinc 23 | z1 'Glow', on disk |
/// | Cy 2   | Air 22  | a1 'Fog'           |
/// | Di 1   | Kelp 21 | k1 'Haze'          |
class StatsHarness extends LibraryHarness {
  StatsHarness.over(this._listens, this._locale, this.clock, bool offline)
    : super(offline: offline);

  /// It is Thursday 3 December 2026, 10:30, unless [now] says otherwise.
  static Future<StatsHarness> create(
    List<Listen> listens, {
    int? now,
    String locale = mondayFirst,
    bool offline = false,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final harness = StatsHarness.over(
      listens,
      locale,
      FakeClock(startUtcMs: now ?? winter(2026, 12, 3, 10, 30)),
      offline,
    );
    await harness.start();
    return harness;
  }

  final List<Listen> _listens;
  final String _locale;
  final FakeClock clock;
  final _diagnostics = testValue<HistoryDiagnostics?>(null);

  /// The passes of the history sync that were begun; each is out until the test
  /// completes it.
  final historyPasses = <Completer<PassOutcome>>[];

  /// What a history sync that failed waits for before its next try.
  final historyTimers = FakeTimers();

  /// Every state the page was in while it was drawn, oldest first.
  final states = <StatsState>[];

  ProviderSubscription<StatsState>? _page;

  SteeredStats get stats =>
      container.read(listeningStatsServiceProvider) as SteeredStats;

  @override
  List<Override> get overrides => [
    clockProvider.overrideWithValue(clock),
    zoneOffsetProvider.overrideWithValue(pacificZone),
    capabilitiesProvider.overrideWithValue(
      Capabilities(platform: TargetPlatform.macOS, localeName: _locale),
    ),
    listeningStatsServiceProvider.overrideWith(
      (ref) => SteeredStats(
        ref.read(listeningStatsRepositoryProvider),
        ref.read(historySnapshotServiceProvider),
      ),
    ),
    historyDiagnosticsProvider.overrideWith(
      (ref) => switch (ref.watch(_diagnostics)) {
        null => const Stream.empty(),
        final known => Stream.value(known),
      },
    ),
    historyRunnerProvider.overrideWithValue(
      SingleFlightRunner(
        name: 'history',
        pass: (_) {
          final pass = Completer<PassOutcome>();
          historyPasses.add(pass);
          return pass.future;
        },
        backoff: BackoffSchedule(),
        timer: historyTimers.create,
      ),
    ),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    for (final (artistId, artist, albumId, album, uuid, title) in const [
      (4, 'Ann', 24, 'Moth', 'm1', 'Ember'),
      (3, 'Bo', 23, 'Zinc', 'z1', 'Glow'),
      (2, 'Cy', 22, 'Air', 'a1', 'Fog'),
      (1, 'Di', 21, 'Kelp', 'k1', 'Haze'),
    ]) {
      await seed.artist(artistId, artist);
      await seed.album(albumId, artistId: artistId, name: album);
      await seed.track(
        uuid,
        title: title,
        artistId: artistId,
        artistName: artist,
        albumId: albumId,
        albumName: album,
        downloaded: uuid == 'z1',
      );
    }
    for (final made in _listens) {
      await hear(made);
    }
  }

  /// A listen is recorded.
  Future<void> hear(Listen made) => _seed.listen(
    made.at,
    made.seconds,
    track: made.track,
    pending: made.isPending,
  );

  late final _seed = CatalogSeed(db);

  /// What is known of the history sync.
  set diagnostics(HistoryDiagnostics value) =>
      container.read(_diagnostics.notifier).set(value);

  /// The first history sync of this device, or another one, ends well.
  Future<void> historySynced() => container
      .read(lastSyncsProvider.notifier)
      .start(SyncJob.history)
      .endedWell();

  StatsState get state => container.read(statsStateProvider);

  StatsCommands get commands => container.read(statsCommandsProvider);

  /// Opens the page and draws it.
  void press() {
    container.read(navigationCommandsProvider).open(const OpenStats());
    draw();
  }

  void draw() => _page = container.listen(
    statsStateProvider,
    (_, state) => states.add(state),
    fireImmediately: true,
  );

  /// Something else is drawn in its place.
  void stopDrawing() => _page!.close();

  /// Opens the page on [frame] and waits for its numbers.
  Future<StatsState> open([StatsFrame frame = StatsFrame.month]) {
    press();
    commands.setFrame(frame);
    return showsNumbers();
  }

  Future<StatsState> showsNumbers() => shows((state) => state.numbers != null);

  Future<StatsState> shows(bool Function(StatsState state) matches) =>
      container.shows(statsStateProvider, matches, describe: _describe);

  /// Waits until the [index]th snapshot asked for has been answered, and the
  /// page has heard of it.
  Future<void> answered(int index) async {
    await stats.answers[index].then<void>((_) {}, onError: (Object _) {});
    await container.pump();
  }
}

/// The product's own snapshots, which a test can hold up or have fail.
class SteeredStats extends ListeningStatsService {
  SteeredStats(super.stats, super.snapshots);

  /// The ranges asked for, oldest first, and what was answered to each.
  final asked = <StatsRange>[];
  final answers = <Future<StatsSnapshot>>[];

  /// Set to hold every answer up until the test completes its gate.
  bool holdsUp = false;
  final gates = <Completer<void>>[];

  /// Whether the snapshots asked for from here on fail.
  bool fails = false;

  @override
  Future<StatsSnapshot> snapshot(StatsRange range) {
    asked.add(range);
    final answer = _answer(range, fails: fails);
    answers.add(answer);
    return answer;
  }

  Future<StatsSnapshot> _answer(StatsRange range, {required bool fails}) async {
    if (holdsUp) {
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    }
    if (fails) throw StateError('the history cannot be read');
    return super.snapshot(range);
  }
}

extension ShownStats on StatsState {
  Map<String, String> get totals => {
    for (final total in numbers!.totals) total.label: total.value,
  };

  String get listeningTime => totals['Listening time']!;

  List<StatsBar> get bars => numbers!.chart.bars;

  StatsTopList topList(ItemKind kind) =>
      numbers!.topLists.singleWhere((list) => list.kind == kind);

  StatsRow row(ItemKind kind, String name) =>
      topList(kind).rows.singleWhere((row) => row.name == name);

  /// The labels of the picker's cells for which [holds].
  List<String> cells(bool Function(StatsPickerCell cell) holds) => [
    for (final cell in picker!.cells)
      if (holds(cell)) cell.label,
  ];
}

String _nameOf(LoadStatus status) => switch (status) {
  LoadingStatus() => 'loading',
  EmptyStatus() => 'empty',
  ErrorStatus() => 'failed',
  ReadyStatus() => 'ready',
};

String _describe(StatsState? state) => state == null
    ? 'nothing'
    : '${_nameOf(state.status)}, ${state.title}, note: ${state.note}, '
          '${state.numbers?.fields}, picker: ${state.picker?.title}';
