import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/suggestions/suggestions_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/steered_library_harness.dart';
import '../../helpers/steered_snapshots.dart';
import '../../repositories/catalog_seed.dart';
import '../settings/settings_harness.dart' show HeldSettings;

const rediscover = SuggestionRail.rediscover;
const moreFromArtists = SuggestionRail.moreFromArtists;

/// The titles 'Old 01' and so on, from [first] to [last].
List<String> old(int first, int last) => [
  for (var n = first; n <= last; n++) oldTitle(n),
];

String oldTitle(int n) => 'Old ${'$n'.padLeft(2, '0')}';

/// The uuid of 'Old [n]'. They sort the other way round than the titles.
String oldId(int n) => 'r-${99 - n}';

/// Home's rails over a small library.
///
/// To rediscover are 'Old 01' and so on, the most listened to first; a rail
/// has room for 20. Of the artists listened to lately, Foxtrot, the more so,
/// has Ash (m9), Birch (m8) and Cedar (m7) that were never played, and Echo has
/// Dune (m6): two of an artist at most, so Cedar waits.
class SuggestionsHarness extends SteeredLibraryHarness {
  SuggestionsHarness._({
    required super.offline,
    required int oldTracks,
    required Set<String> onDevice,
    required FutureOr<AppSettings> settings,
  }) : _oldTracks = oldTracks,
       _onDevice = onDevice,
       settings = HeldSettings(settings),
       super(codecs: const CodecSupport.unknown());

  /// Not listened to yet. The tracks [onDevice] are downloaded.
  static Future<SuggestionsHarness> create({
    bool offline = false,
    int oldTracks = 22,
    Set<String> onDevice = const {},
    FutureOr<AppSettings> settings = const AppSettings(),
  }) async {
    final harness = SuggestionsHarness._(
      offline: offline,
      oldTracks: oldTracks,
      onDevice: onDevice,
      settings: settings,
    );
    await harness.start();
    return harness;
  }

  /// Listened to until both rails have their first rows.
  static Future<SuggestionsHarness> opened({
    int oldTracks = 22,
    Set<String> onDevice = const {},
  }) async {
    final harness = await create(oldTracks: oldTracks, onDevice: onDevice);
    harness.listen();
    await harness.showsNames({
      rediscover: old(1, oldTracks.clamp(0, 20)),
      moreFromArtists: firstOfArtists,
    });
    return harness;
  }

  static const firstOfArtists = ['Ash', 'Dune', 'Birch'];
  static const _day = 24 * 60 * 60 * 1000;

  final int _oldTracks;
  final Set<String> _onDevice;
  final HeldSettings settings;
  final clock = FakeClock();
  late final snapshots = SteeredSnapshots(db, clock: clock);
  late final CatalogSeed _seed;
  ProviderSubscription<SuggestionsState>? _view;

  @override
  List<Override> get overrides => [
    ...super.overrides,
    clockProvider.overrideWithValue(clock),
    historySnapshotServiceProvider.overrideWithValue(snapshots),
    settingsProvider.overrideWith(() => settings),
  ];

  @override
  Future<void> seed(CatalogSeed seed) async {
    _seed = seed;
    await db.transaction(() async {
      for (final (id, name) in const [
        (1, 'Golf'),
        (2, 'Foxtrot'),
        (3, 'Echo'),
      ]) {
        await seed.artist(id, name);
      }
      for (var n = 1; n <= _oldTracks; n++) {
        await _track(oldId(n), oldTitle(n), artist: 1);
        await _play(oldId(n), seconds: 170.0 - n, daysAgo: 40);
        await _play(oldId(n), seconds: 170.0 - n, daysAgo: 50);
      }
      for (final (uuid, title, artist) in const [
        ('m9', 'Ash', 2),
        ('m8', 'Birch', 2),
        ('m7', 'Cedar', 2),
        ('m6', 'Dune', 3),
        ('p2', 'Heard of Foxtrot', 2),
        ('p3', 'Heard of Echo', 3),
      ]) {
        await _track(uuid, title, artist: artist);
      }
      await _play('p2', seconds: 170, daysAgo: 3);
      await _play('p3', seconds: 160, daysAgo: 3);
    });
  }

  Future<void> _track(String uuid, String title, {required int artist}) =>
      _seed.track(
        uuid,
        title: title,
        artistId: artist,
        artistName: 'artist $artist',
        downloaded: _onDevice.contains(uuid),
      );

  Future<void> _play(
    String uuid, {
    required double seconds,
    required int daysAgo,
  }) =>
      _seed.play(uuid, seconds: seconds, at: clock.nowUtcMs() - daysAgo * _day);

  /// The user hears [uuid] to its end, on this device or another: it is no
  /// suggestion of a snapshot that is taken from now on.
  Future<void> hear(String uuid) => _seed.play(
    uuid,
    seconds: 180,
    at: clock.nowUtcMs() - const Duration(minutes: 5).inMilliseconds,
  );

  Future<void> rename(String uuid, String title) =>
      writeMetadata(uuid, TrackmetadataCompanion(title: Value(title)));

  /// The track [uuid] becomes the current one of the player.
  Future<void> startElsewhere(String uuid) async {
    final TrackScope(track: current) = await track(uuid);
    // Nothing may have built the player yet.
    container.read(queuePlayerProvider);
    player.report(
      AudioState(
        playback: PlaybackSlice(
          currentTrack: current,
          status: PlayerStatus.playing,
        ),
      ),
    );
  }

  /// Changes the setting that shows [rail].
  void setShown(SuggestionRail rail, {required bool isShown}) {
    unawaited(settings.set(shownSettingOf(rail), isShown));
    settings.writes.last.succeed();
  }

  /// Listens to the rails, as their view does until [leave].
  SuggestionsState listen() =>
      (_view ??= container.listen(suggestionsStateProvider, (_, _) {})).read();

  void leave() {
    _view!.close();
    _view = null;
  }

  SuggestionsState get state => container.read(suggestionsStateProvider);

  SuggestionsCommands get commands =>
      container.read(suggestionsCommandsProvider);

  /// How often picks were asked for.
  int get loads => snapshots.asked.length;

  /// Every new snapshot waits until the returned one is completed.
  Completer<void> holdLoads() {
    final gate = Completer<void>();
    snapshots.captureGate = gate.future;
    return gate;
  }

  set areLoadsFailing(bool value) => snapshots.isFailing = (_) => value;

  /// The first state that [matches]; fails with the last one when none does.
  Future<SuggestionsState> shows(
    bool Function(SuggestionsState state) matches,
  ) => container.shows(suggestionsStateProvider, matches, describe: _describe);

  Future<SuggestionsState> showsNames(
    Map<SuggestionRail, List<String>> names,
  ) => shows((state) => '${state.names}' == '$names');

  /// Every state from now on, as it comes.
  List<SuggestionsState> recordStates() {
    final states = <SuggestionsState>[];
    container.listen(suggestionsStateProvider, (_, state) => states.add(state));
    return states;
  }

  List<String> get toasts => [
    for (final toast in queuedToasts(container)) toast.message,
  ];
}

extension ShownRails on SuggestionsState {
  /// Null while [rail] is left out.
  ShownSuggestionRail? of(SuggestionRail rail) =>
      rails.where((shown) => shown.rail == rail).firstOrNull;

  Map<SuggestionRail, List<String>> get names => {
    for (final shown in rails)
      shown.rail: [for (final row in shown.rows) row.track.title],
  };

  Map<SuggestionRail, LoadStatus> get statuses => {
    for (final shown in rails) shown.rail: shown.status,
  };
}

String _describe(SuggestionsState? state) => state == null
    ? 'nothing'
    : 'busy: ${state.isBusy}, ${state.rails.map(_describeRail)}';

String _describeRail(ShownSuggestionRail shown) =>
    '${shown.rail.name} ${shown.status} then ${shown.updateStatus} '
    '${[for (final row in shown.rows) row.track.title]}';

/// Fails when a rail is ready without rows, or has a track twice.
void expectWhole(SuggestionsState state) {
  for (final shown in state.rails) {
    final ids = [for (final row in shown.rows) row.track.id];
    expect(ids.toSet(), hasLength(ids.length), reason: '$ids');
    expect(shown.status is ReadyStatus, ids.isNotEmpty, reason: '$shown');
  }
}
