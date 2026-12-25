// The number of possible duplicates, and Home's shortcut with it, after a pair
// was decided on.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/app/library_tool.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:frontend/services/duplicates/possible_duplicates_count.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/library_tools.dart';

import '../../helpers/fake_duplicates_server.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';

class _Harness {
  final server = FakeDuplicatesServer(fivePairs());
  final sync = RecordingTrackSync();
  late final container = testContainer(
    offline: false,
    overrides: [
      libraryToolsApiProvider.overrideWithValue(server),
      trackSyncProvider.overrideWith(() => sync),
      uploadsAdvertisedProvider.overrideWithValue(false),
      downloadedStatsProvider.overrideWith(
        (ref) => Stream.value(
          const DownloadsUsage(trackCount: 12, bytes: 9000, quality: null),
        ),
      ),
      libraryToolsFeatureProvider.overrideWith(
        (ref) async => const AdvertisedFeature(
          LibraryToolsFeature(
            version: 1,
            serverDelete: true,
            duplicateReview: true,
          ),
          fromCache: false,
        ),
      ),
    ],
  );

  /// What Home's shortcut showed as its number, once for each announcement.
  final numbers = <int?>[];

  /// Shows Home's shortcuts until they have their numbers.
  Future<void> showHome() async {
    await readTestProvider(container, libraryToolsFeatureProvider);
    await container.read(trackSyncProvider.future);
    container.listen(homeShortcutsProvider, (_, shortcuts) {
      numbers.add(_number(shortcuts));
    });
    await showsNumber(5);
    await container.read(downloadedStatsProvider.future);
    await container.pump();
    numbers.clear();
  }

  static int? _number(List<HomeShortcut> shortcuts) => shortcuts
      .where((shortcut) => shortcut.label == 'Possible duplicates')
      .firstOrNull
      ?.count;

  Future<void> showsNumber(int number) => waitForEmission<List<HomeShortcut>>(
    subscribe: (onValue) => container
        .listen(
          homeShortcutsProvider,
          (_, shortcuts) => onValue(shortcuts),
          fireImmediately: true,
        )
        .close,
    matches: (shortcuts) => _number(shortcuts) == number,
  );

  Future<void> settled() => waitForEmission<Map<String, PairDecision>>(
    subscribe: (onValue) => container
        .listen(
          duplicatesDecisionsProvider,
          (_, now) => onValue(now),
          fireImmediately: true,
        )
        .close,
    matches: (now) => now.values.every((decision) => !decision.isBeingSent),
  );

  DuplicatesDecisionCommands get commands =>
      container.read(duplicatesDecisionCommandsProvider);

  int get reads => server.callsOf('duplicateSummary').length;
}

void main() {
  _homeTests();
  _unreadTests();
}

void _homeTests() {
  test("Home's shortcut follows a pair that is set aside, taken back or "
      'restored, without a sync, and is announced once for each new '
      'number', () async {
    final h = _Harness();
    await h.showHome();
    final [m, f, ...] = h.server.pairs;
    h.commands.setAside(m);
    await h.showsNumber(4);
    queuedToasts(h.container).single.action!.onPressed();
    await h.showsNumber(5);
    h.commands.setAside(f);
    await h.showsNumber(4);
    h.commands.restore(f);
    await h.showsNumber(5);
    expect(h.numbers, [4, 5, 4, 5]);
    expect((h.sync.syncs, h.sync.freshSyncs), (0, 0));
    expect(h.sync.userSyncs, isEmpty);

    // A sync after which the number is the same.
    h.sync
      ..set(const TrackSyncState(isSyncing: true, library: SyncingLine()))
      ..set(const TrackSyncState());
    expect(await h.container.read(possibleDuplicatesCountProvider.future), 5);
    await h.container.pump();
    expect(h.numbers, [4, 5, 4, 5]);
  });
}

void _unreadTests() {
  test('only a decision that went through reads the number again, and only '
      'while something shows it', () async {
    final h = _Harness();
    await h.showHome();
    final [m, f, x, ...] = h.server.pairs;
    final before = h.reads;
    h.server.errors[DuplicatesCall.dismiss] = apiError(409, 'busy');
    h.commands.setAside(m);
    await h.settled();
    h.server.errors.clear();
    h.server.forget('f1');
    h.commands.setAside(f);
    await h.settled();
    await h.container.pump();
    expect(h.reads, before);
    h.commands.setAside(x);
    await h.showsNumber(3);
    expect(h.reads, before + 1);

    final unwatched = _Harness();
    unwatched.commands.setAside(unwatched.server.pairs.first);
    await unwatched.settled();
    await unwatched.container.pump();
    expect(unwatched.server.idsOn('dismissed'), ['m1|m2']);
    expect(unwatched.reads, 0);
  });
}
