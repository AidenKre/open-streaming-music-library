import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart' show testApiClient;
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/duplicates/possible_duplicates_count.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/duplicate_fixtures.dart';
import '../../helpers/fake_library_tools_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/test_offline.dart';

/// The count over a server whose reads the test answers one by one.
class _Harness {
  _Harness({
    LibraryToolsApi? api,
    bool isOffline = false,
    bool duplicateReview = true,
    bool fromCache = false,
  }) : offline = TestOffline(isOffline) {
    server.onDuplicateSummary = () => answers[reads - 1].future;
    container = testContainer(
      overrides: [
        libraryToolsApiProvider.overrideWithValue(api ?? server),
        trackSyncProvider.overrideWith(() => sync),
        offlineModeProvider.overrideWith(() => offline),
        libraryToolsFeatureProvider.overrideWith(
          (ref) async => AdvertisedFeature(
            LibraryToolsFeature(
              version: 1,
              serverDelete: true,
              duplicateReview: duplicateReview,
            ),
            fromCache: fromCache,
          ),
        ),
      ],
    );
  }

  final server = FakeLibraryToolsApi();
  final sync = RecordingTrackSync();
  final TestOffline offline;
  final answers = List.generate(4, (_) => Completer<DuplicateSummaryDto>());
  late final ProviderContainer container;

  int get reads => server.callsOf('duplicateSummary').length;

  /// What a watcher sees now.
  int? get shown => container.read(possibleDuplicatesCountProvider).value;

  /// Starts watching, once the server's features and the sync are known.
  Future<ProviderSubscription<Object?>> watch() async {
    await readTestProvider(container, libraryToolsFeatureProvider);
    await container.read(trackSyncProvider.future);
    return container.listen(possibleDuplicatesCountProvider, (_, _) {});
  }

  Future<int?> settled() =>
      container.read(possibleDuplicatesCountProvider.future);

  Future<int?> answer(int read, DuplicateSummaryDto summary) {
    answers[read].complete(summary);
    return settled();
  }

  void startSync() =>
      sync.set(const TrackSyncState(isSyncing: true, library: SyncingLine()));

  void endSync() => sync.set(const TrackSyncState());
}

void _summaryTests() {
  group('the summary', () {
    test('unknown before the answer, then the open pairs of all three '
        'bands', () async {
      final h = _Harness();
      await h.watch();
      expect(h.reads, 1);
      expect(h.shown, isNull);
      final count = await h.answer(
        0,
        dupSummary(open: 3, strongOpen: 40, possibleOpen: 500, dismissed: 9),
      );
      expect(count, 543);
      expect(h.shown, 543);
    });

    test('no open pair is a known 0', () async {
      final h = _Harness();
      await h.watch();
      expect(await h.answer(0, dupSummary(dismissed: 9)), 0);
    });

    for (final (band, summary) in [
      ('exact', dupSummary(open: null, strongOpen: 2, possibleOpen: 3)),
      ('strong', dupSummary(open: 1, strongOpen: null, possibleOpen: 3)),
      ('possible', dupSummary(open: 1, strongOpen: 2, possibleOpen: null)),
    ]) {
      test('unknown when the $band count is', () async {
        final h = _Harness();
        await h.watch();
        expect(await h.answer(0, summary), isNull);
      });
    }

    test('a failed read makes a known number unknown', () async {
      final h = _Harness();
      await h.watch();
      expect(await h.answer(0, dupSummary(open: 3)), 3);
      h.startSync();
      h.endSync();
      expect(h.shown, 3);
      h.answers[1].completeError(apiError(500, 'boom', retryable: true));
      expect(await h.settled(), isNull);
      expect(h.shown, isNull);
      expect(h.reads, 2);
    });
  });
}

void _againTests() {
  group('read again', () {
    test('once a library sync ends, not when it starts and not for a single '
        'track; the old number stands until the answer', () async {
      final h = _Harness();
      await h.watch();
      await h.answer(0, dupSummary(open: 3));

      h.sync.set(const TrackSyncState(isSyncing: true));
      h.endSync();
      h.startSync();
      expect(h.shown, 3);
      expect(h.reads, 1);

      h.endSync();
      expect(h.shown, 3);
      expect(h.reads, 2);
      expect(await h.answer(1, dupSummary(open: 2)), 2);
    });

    test('the answer to an older read is dropped', () async {
      final h = _Harness();
      await h.watch();
      h.startSync();
      h.endSync();
      expect(h.shown, isNull);
      expect(h.reads, 2);

      expect(await h.answer(1, dupSummary(open: 2)), 2);
      expect(await h.answer(0, dupSummary(open: 3)), 2);
      expect(h.shown, 2);
    });

    test('on reconnect; offline the number is unknown and nothing is '
        'asked', () async {
      final h = _Harness();
      await h.watch();
      await h.answer(0, dupSummary(open: 3));

      h.offline.set(true);
      expect(h.shown, isNull);
      h.startSync();
      h.endSync();
      expect(h.shown, isNull);
      expect(h.reads, 1);

      h.offline.set(false);
      expect(h.shown, isNull);
      expect(h.reads, 2);
      expect(await h.answer(1, dupSummary(open: 5)), 5);
    });
  });
}

void _nothingAskedTests() {
  group('nothing is asked', () {
    test('while nobody watches; the next watcher reads afresh', () async {
      final h = _Harness();
      final watcher = await h.watch();
      await h.answer(0, dupSummary(open: 3));
      watcher.close();
      await h.container.pump();
      h.startSync();
      h.endSync();
      await h.container.pump();
      expect(h.reads, 1);

      await h.watch();
      expect(h.reads, 2);
      expect(h.shown, isNull);
      expect(await h.answer(1, dupSummary(open: 2)), 2);
    });

    for (final (name, harness) in [
      (
        'when the server does not offer the review',
        () => _Harness(duplicateReview: false),
      ),
      (
        'for an offer known only from the cache',
        () => _Harness(fromCache: true),
      ),
    ]) {
      test(name, () async {
        final h = harness();
        await h.watch();
        h.startSync();
        h.endSync();
        expect(await h.settled(), isNull);
        expect(h.reads, 0);
      });
    }

    test('for a read that went offline while it waited for the server '
        'check', () async {
      final db = testDatabase();
      await seedTestBinding(db);
      final gate = ControlledGate(db);
      addTearDown(gate.dispose);
      final requests = <String>[];
      final h = _Harness(
        api: LibraryToolsApi(
          api: testApiClient(
            'http://test',
            MockClient((request) async {
              requests.add(request.url.path);
              return http.Response(jsonEncode(_summaryJson), 200);
            }),
          ),
          gate: gate.gate,
        ),
      );
      await h.watch();
      h.offline.set(true);
      expect(h.shown, isNull);
      await verifyGate(gate, url: 'http://test', instanceId: testInstanceId);

      h.offline.set(false);
      expect(await h.settled(), 7);
      expect(requests, ['/tracks/duplicates/summary']);
    });
  });
}

const _summaryJson = {
  'bands': {
    'exact': {'open': 4, 'dismissed': 0},
    'strong': {'open': 2, 'dismissed': 0},
    'possible': {'open': 1, 'dismissed': 0},
  },
  'coverage': {
    'exact': <String, Object?>{},
    'fingerprint': <String, Object?>{},
    'match': <String, Object?>{},
  },
  'fingerprinter': null,
};

void main() {
  _summaryTests();
  _againTests();
  _nothingAskedTests();
}
