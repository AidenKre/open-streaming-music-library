import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/download/track_downloader.dart'
    show DownloadsLeftByReset;
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/queue_warm_service.dart';
import 'package:frontend/services/recap_export_files.dart';
import 'package:frontend/services/recap_export_platform.dart';
import 'package:frontend/services/session_event_log.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/devices.dart';
import '../helpers/fake_recap_export_platform.dart';
import '../helpers/fake_secure_backend.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

class _ResetQueuePlayer extends QueuePlayer {
  int stopCalls = 0;
  int quiesceCalls = 0;

  @override
  AudioState build() => const AudioState();

  @override
  Future<void> stop() async {
    stopCalls++;
    state = const AudioState();
  }

  @override
  Future<void> quiesce() async => quiesceCalls++;
}

/// Records the order in which it was reset, under its own [label] and
/// priority. Used to verify the priority-sorted invocation contract.
LocalResettable _recording(String label, int priority, List<String> log) =>
    RecordingWipe(
      label,
      [],
      priority: priority,
      onReset: () async {
        log.add(label);
      },
    );

/// Throws on reset to verify per-resettable try/catch isolation.
LocalResettable _throwing(int priority, List<String> log) => RecordingWipe(
  'throwing',
  [],
  priority: priority,
  onReset: () async {
    log.add('threw');
    throw StateError('boom');
  },
);

/// The preferences the end-to-end cases start from.
const _seededPreferences = <String, Object>{
  'serverUrl': 'http://localhost:8000',
  'settings.streamQuality': '320',
  'settings.downloadQuality': '128',
  'lastRevision': 123,
  'audioVolume': 0.42,
  'future.key': 'also removed',
};

/// A binding repository that only fences: [onFence] runs at the fence (it
/// may throw), and nothing else of the repository is used by a reset.
class _FenceOnly extends Fake implements ServerBindingRepository {
  _FenceOnly([this.onFence]);
  final void Function()? onFence;
  @override
  Future<void> fence() async => onFence?.call();
}

/// Mock preferences of their own, with the keys the end-to-end cases wipe.
Future<SharedPreferences> _freshPreferences() async {
  SharedPreferences.setMockInitialValues({..._seededPreferences});
  return SharedPreferences.getInstance();
}

void main() {
  group('LocalResetService end-to-end', () {
    late AppDatabase db;
    late Directory tempDir;
    late LocalCoverArtStore coverStore;
    late DownloadManager downloadManager;
    late SharedPreferences prefs;
    late _ResetQueuePlayer audio;
    late ProviderContainer container;
    late FakeSecureBackend secure;
    late CredentialStore credentials;
    late SessionEventLogFile sessionLog;

    // The real default registry over the real subsystems; the recap export
    // platform is a fake, so no reset reaches the native recap folder.
    ProviderContainer scopeWith({
      SharedPreferences? preferences,
      CredentialStore? store,
      SessionEventLogFile? log,
      bool disposeAtEnd = true,
    }) => testContainer(
      db: db,
      offline: true,
      disposeAtEnd: disposeAtEnd,
      overrides: [
        sharedPreferencesProvider.overrideWith(
          (_) async => preferences ?? prefs,
        ),
        localCoverArtStoreProvider.overrideWithValue(coverStore),
        downloadManagerProvider.overrideWithValue(downloadManager),
        coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
        queuePlayerProvider.overrideWith(() => audio),
        credentialStoreProvider.overrideWithValue(store ?? credentials),
        recapExportPlatformProvider.overrideWithValue(
          FakeRecapExportPlatform(tempDir),
        ),
        if (log != null) sessionEventLogFileProvider.overrideWithValue(log),
      ],
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();

      // The scope, the download manager, the database and the directory are
      // released in this order by the tearDown below.
      db = testDatabase(closeAtEnd: false);
      tempDir = await Directory.systemTemp.createTemp(
        'local-reset-service-test',
      );
      final api = testApiClient(
        'http://localhost:8000',
        MockClient((_) async => fail('the reset test makes no requests')),
      );
      coverStore = await LocalCoverArtStore.create(
        directoryProvider: () async => tempDir,
        apiClient: api,
      );
      downloadManager = DownloadManager(
        apiClient: api,
        db: db,
        coverArtStore: coverStore,
        directoryProvider: () async => tempDir,
      );
      audio = _ResetQueuePlayer();
      secure = FakeSecureBackend();
      credentials = CredentialStore(
        secure: secure,
        directory: Directory(p.join(tempDir.path, 'app-support')),
        capabilities: macDevice,
      );
      // The session log lives next to the credential fallback file, in the
      // app's support folder.
      sessionLog = SessionEventLogFile(
        Directory(p.join(tempDir.path, 'app-support')),
      );

      container = scopeWith(log: sessionLog, disposeAtEnd: false);
    });

    tearDown(() async {
      container.dispose();
      downloadManager.dispose();
      await db.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('reset returns the frontend to local first-run state', () async {
      final tracksDir = Directory(p.join(tempDir.path, 'tracks'));
      await tracksDir.create(recursive: true);
      final downloadFile = File(p.join(tracksDir.path, 'reset-track.m4a'));
      await downloadFile.writeAsBytes([1, 2, 3]);
      final partialFile = File(p.join(tracksDir.path, 'partial.m4a.partial'));
      await partialFile.writeAsBytes([4, 5, 6]);
      await coverStore.fileFor(77).writeAsBytes([9]);
      for (final entry in _seededPreferences.entries) {
        final value = entry.value;
        if (value is String) await prefs.setString(entry.key, value);
        if (value is int) await prefs.setInt(entry.key, value);
        if (value is double) await prefs.setDouble(entry.key, value);
      }
      await sessionLog.append('Stored sign-in dropped at launch: reason=x');
      expect(
        sessionLog.file.existsSync(),
        isTrue,
        reason: 'the session log exists before the reset',
      );

      await db.customStatement(
        "INSERT INTO artists (id, name) VALUES (1, 'Reset Artist')",
      );
      await db.customStatement(
        "INSERT INTO tracks "
        "(uuid_id, created_at, last_updated, revision, file_path) "
        "VALUES ('reset-track', 1, 2, 1, ?)",
        [downloadFile.path],
      );
      await db.customStatement(
        "INSERT INTO trackmetadata "
        "(uuid_id, title, duration, bitrate_kbps, sample_rate_hz, channels, "
        "has_album_art, cover_art_id) "
        "VALUES ('reset-track', 'Reset Song', 120, 320, 44100, 2, 1, 77)",
      );
      await db.customStatement(
        "INSERT INTO fts_tracks "
        "(rowid, title, artist_name, album_name) "
        "VALUES (1, 'Reset Song', 'Reset Artist', '')",
      );

      container.read(offlineModeProvider.notifier).enterOffline();
      expect(container.read(offlineModeProvider), isTrue);

      await container.read(localResetServiceProvider).reset();

      // Playback is quiesced (the first participant), not wiped.
      expect(audio.quiesceCalls, 1);
      expect(audio.stopCalls, 0);
      // Reset deliberately does NOT publish a `true → false` offline
      // transition — that would fire the app-level recovery listener (sync,
      // resume downloads) against state mid-wipe. The notifier itself is
      // disposed when the ProviderScope is rebuilt after a successful reset.
      expect(container.read(offlineModeProvider), isTrue);
      expect(prefs.getKeys(), isEmpty);
      expect(downloadManager.snapshot(), isEmpty);
      expect(downloadFile.existsSync(), isFalse);
      expect(partialFile.existsSync(), isFalse);
      expect(tracksDir.existsSync(), isFalse);
      expect(coverStore.has(77), isFalse);
      expect(
        sessionLog.file.existsSync(),
        isFalse,
        reason: 'the session log is local state too',
      );
      expect(await db.select(db.tracks).get(), isEmpty);
      expect(await db.select(db.trackmetadata).get(), isEmpty);
      expect(await db.select(db.artists).get(), isEmpty);

      final ftsRows = await db
          .customSelect(
            "SELECT rowid FROM fts_tracks WHERE fts_tracks MATCH '\"Reset\"*'",
          )
          .get();
      expect(ftsRows, isEmpty);
    });

    // The reset deletes downloads only through the owned-file clean-up's
    // checks. A recorded file outside the downloads folder is left, the reset
    // says so once, and the next launch finishes the reset: the database wipe
    // removed the row, so nothing is found again and connecting works (no
    // loop).
    test('a downloaded file outside the downloads folder is left, reported '
        'once, and the next launch finishes the reset', () async {
      final outside = Directory(p.join(tempDir.path, 'elsewhere'))
        ..createSync();
      final file = File(p.join(outside.path, 'kept.m4a'))
        ..writeAsBytesSync([4, 2]);
      await db.customStatement(
        "INSERT INTO tracks "
        "(uuid_id, created_at, last_updated, revision, file_path) "
        "VALUES ('kept', 1, 2, 1, ?)",
        [file.path],
      );
      final service = container.read(localResetServiceProvider);

      final failure = await service.reset().then<Object?>(
        (_) => null,
        onError: (Object e) => e,
      );

      expect(failure, isA<LocalResetException>());
      final failures = (failure! as LocalResetException).failures;
      expect(failures.map((f) => f.participant), [downloadManager]);
      expect(failures.single.error, isA<DownloadsLeftByReset>());
      expect((failure as LocalResetException).wipeFailed, isTrue);
      expect(file.readAsBytesSync(), [4, 2]);
      expect(await db.select(db.tracks).get(), isEmpty);
      expect(await service.hasPendingReset(), isTrue);

      await service.completePendingReset();

      expect(await service.hasPendingReset(), isFalse);
      expect(file.readAsBytesSync(), [4, 2]);
    });

    test(
      'reset while offline does not publish a true→false offline transition',
      () async {
        // A `true → false` transition is the signal the app-level recovery
        // listener uses to kick off sync + resume-downloads. During reset
        // that signal is a lie — the URL, prefs, DB, and downloads are all
        // being wiped. So reset must not produce that transition.
        container.read(offlineModeProvider.notifier).enterOffline();
        expect(container.read(offlineModeProvider), isTrue);

        final transitions = <(bool, bool)>[];
        container.listen<bool>(offlineModeProvider, (prev, next) {
          transitions.add((prev ?? false, next));
        }, fireImmediately: false);

        await container.read(localResetServiceProvider).reset();

        final recoveryTransitions = transitions
            .where((t) => t.$1 == true && t.$2 == false)
            .toList();
        expect(
          recoveryTransitions,
          isEmpty,
          reason: 'reset must not look like a normal offline→online recovery',
        );
      },
    );

    test('default registry advertises the expected real subsystems', () {
      final registered = container.read(localResettablesProvider);
      // Identity check of the direct implementors this test holds; the two
      // adapters are private to local_reset_service.dart.
      expect(registered, contains(same(downloadManager)));
      expect(registered, contains(same(coverStore)));
      expect(registered, contains(same(db)));
      expect(registered, contains(same(credentials)));
      expect(registered, contains(same(sessionLog)));
      // CoverArtCacheManager(noop) is registered via the provider override.
      expect(registered.any((r) => r is CoverArtCacheManager), isTrue);
      // 7 direct + 2 adapters = 9 reset steps (playback is a quiesce
      // participant, not a wipe step; the session log file is one when the
      // app gives it).
      expect(registered.any((r) => r is RecapExportFiles), isTrue);
      expect(registered.length, 9);
    });

    // The credential store is a wipe participant: a reset deletes the stored
    // credentials, secure storage and fallback file alike.
    test('reset deletes the stored credentials', () async {
      await credentials.save(testCredentials);
      expect(await credentials.read(), testCredentials);
      await container.read(localResetServiceProvider).reset();
      expect(secure.values, isEmpty);
      expect(await credentials.read(), isNull);
    });

    test('a credential wipe that fails is reported, and the other steps '
        'still run', () async {
      // Neither the secure delete nor the signed-out marker can be written (a
      // failed secure delete alone is covered by the marker file).
      secure.deleteError = StateError('keychain locked');
      final blocker = File(p.join(tempDir.path, 'not-a-directory'));
      await blocker.writeAsString('x');
      credentials = CredentialStore(
        secure: secure,
        directory: Directory(blocker.path),
        capabilities: macDevice,
      );
      await db.customStatement(
        "INSERT INTO tracks (uuid_id, created_at, last_updated, revision) "
        "VALUES ('seeded', 1, 2, 1)",
      );
      expect(await db.select(db.tracks).get(), hasLength(1));
      final c = scopeWith();
      final error = await c
          .read(localResetServiceProvider)
          .reset()
          .then<Object?>((_) => null, onError: (Object e) => e);
      expect(error, isA<LocalResetException>());
      final failures = (error! as LocalResetException).failures;
      expect(failures.map((f) => f.participant), [same(credentials)]);
      expect(await db.select(db.tracks).get(), isEmpty);
    });

    // The real preferences step (registered by default), not a hand copy: it
    // keeps the pending-reset marker for the end of the wipe, and a key it
    // cannot remove fails the step.
    test('the preferences step keeps the reset marker and fails on a key it '
        'cannot remove', () async {
      final fresh = await _freshPreferences();
      final refusing = _RefusingRemovePrefs(fresh, refuse: 'audioVolume');
      final c = scopeWith(preferences: refusing);
      final error = await c
          .read(localResetServiceProvider)
          .reset()
          .then<Object?>((_) => null, onError: (Object e) => e);
      final failures = (error! as LocalResetException).failures;
      expect(failures, hasLength(1));
      expect(failures.single.quiesce, isFalse);
      expect('${failures.single.error}', contains('"audioVolume"'));
      expect(
        refusing.removed,
        isNot(contains(LocalResetService.resetPendingKey)),
        reason: 'the step skips the marker; a failed wipe keeps it',
      );
      expect(fresh.getBool(LocalResetService.resetPendingKey), isTrue);
      expect(fresh.containsKey('audioVolume'), isTrue);
    });

    // A key that cannot be removed does not keep the rest: every other key
    // goes, the failure is still reported and the marker kept, so the next
    // launch tries the refused key again.
    for (final throws in [false, true]) {
      test(
        'the preferences step goes on past a key it cannot remove '
        '(${throws ? 'the removal throws' : 'the platform refuses'})',
        () async {
          final fresh = await _freshPreferences();
          final first = fresh.getKeys().firstWhere(
            (k) => k != LocalResetService.resetPendingKey,
          );
          final refusing = _RefusingRemovePrefs(
            fresh,
            refuse: first,
            throws: throws,
          );
          final c = scopeWith(preferences: refusing);

          final error = await c
              .read(localResetServiceProvider)
              .reset()
              .then<Object?>((_) => null, onError: (Object e) => e);

          final failures = (error! as LocalResetException).failures;
          expect(failures, hasLength(1));
          expect('${failures.single.error}', contains('"$first"'));
          expect(
            fresh.getKeys(),
            {first, LocalResetService.resetPendingKey},
            reason: 'every key after the refused one is removed too',
          );
          expect(
            await c.read(localResetServiceProvider).hasPendingReset(),
            isTrue,
          );
        },
      );
    }

    test('a clean wipe: the preferences step leaves the reset marker; only '
        'the end of the wipe removes it', () async {
      final fresh = await _freshPreferences();
      final recording = _RefusingRemovePrefs(fresh, refuse: '');
      final c = scopeWith(preferences: recording);
      await c.read(localResetServiceProvider).reset();
      expect(
        recording.removed.where((k) => k == LocalResetService.resetPendingKey),
        hasLength(1),
      );
      expect(recording.removed.last, LocalResetService.resetPendingKey);
      expect(fresh.getKeys(), isEmpty);
    });
  });

  // A durable marker makes an interrupted or failed reset finish before
  // anything binds.
  group('the pending-reset marker', () {
    late SharedPreferences markerPrefs;
    setUp(() async {
      SharedPreferences.setMockInitialValues({'serverUrl': 'http://a'});
      markerPrefs = await SharedPreferences.getInstance();
    });

    // Offline, with a repository that only fences: a case that asserts the
    // binding row itself passes [db] and gets the real repository.
    ProviderContainer containerWith(
      List<LocalResettable> registry, {
      List<Quiescable> quiescables = const [],
      ServerBindingRepository? bindings,
      AppDatabase? db,
      SharedPreferences? preferences,
    }) {
      return testContainer(
        db: db,
        offline: true,
        overrides: [
          sharedPreferencesProvider.overrideWith(
            (_) async => preferences ?? markerPrefs,
          ),
          localQuiescablesProvider.overrideWithValue(quiescables),
          localResettablesProvider.overrideWithValue(registry),
          if (bindings != null || db == null)
            serverBindingRepositoryProvider.overrideWithValue(
              bindings ?? _FenceOnly(),
            ),
        ],
      );
    }

    test('is set before the fence, survives the wipe, and is cleared once '
        'every step succeeded', () async {
      final seen = <bool?>[];
      bool? marker() => markerPrefs.getBool('resetPending');
      final c = containerWith([
        RecordingWipe(
          'above',
          [],
          priority: ResetPriority.wipeDatabase,
          onReset: () async => seen.add(marker()),
        ),
        ClearPrefsWipe(keepMarker: true),
        RecordingWipe(
          'below',
          [],
          priority: ResetPriority.clearPreferences - 1,
          onReset: () async => seen.add(marker()),
        ),
      ], bindings: _FenceOnly(() => seen.add(marker())));
      await c.read(localResetServiceProvider).reset();
      expect(
        seen,
        [true, true, true],
        reason:
            'set at the fence, and before and after the preferences '
            'wipe',
      );
      expect(markerPrefs.getBool('resetPending'), isNull);
      expect(
        markerPrefs.getKeys(),
        isEmpty,
        reason: 'the preferences wipe ran between the two probes',
      );
      expect(
        await c.read(localResetServiceProvider).hasPendingReset(),
        isFalse,
      );
    });

    test('a failed wipe step keeps it', () async {
      final c = containerWith([_throwing(10, [])]);
      await expectLater(
        c.read(localResetServiceProvider).reset(),
        throwsA(isA<LocalResetException>()),
      );
      expect(await c.read(localResetServiceProvider).hasPendingReset(), isTrue);
    });

    // The marker is what makes the next launch finish an interrupted wipe. A
    // reset that could not save it stops before the fence: nothing is quiesced,
    // fenced or wiped.
    test('a marker that cannot be saved aborts before the fence; nothing is '
        'wiped', () async {
      final log = <String>[];
      final quiesceLog = <String>[];
      final refusing = _RefusingMarkerPrefs(markerPrefs);
      final c = containerWith(
        [_recording('wipe', 10, log)],
        quiescables: [RecordingQuiescable('counting', quiesceLog)],
        db: testDatabase(),
        preferences: refusing,
      );
      await c
          .read(serverBindingRepositoryProvider)
          .ensureProvisional('http://a');

      await expectLater(
        c.read(localResetServiceProvider).reset(),
        throwsA(isA<LocalResetAbortedException>()),
      );

      expect(refusing.refusedMarker, isTrue, reason: 'the save was asked');
      expect(log, isEmpty, reason: 'nothing is wiped');
      expect(quiesceLog, isEmpty, reason: 'nothing is quiesced');
      expect(
        await c.read(serverBindingRepositoryProvider).current(),
        isNotNull,
        reason: 'not fenced',
      );
      expect(markerPrefs.getString('serverUrl'), 'http://a');
    });

    test('a fence that fails aborts with the marker kept', () async {
      final c = containerWith(
        [],
        bindings: _FenceOnly(() => throw StateError('disk full')),
      );
      await expectLater(
        c.read(localResetServiceProvider).reset(),
        throwsA(isA<LocalResetAbortedException>()),
      );
      expect(markerPrefs.getBool('resetPending'), isTrue);
    });

    test('completePendingReset fences and wipes without quiescing, then '
        'clears it', () async {
      final log = <String>[];
      final quiesceLog = <String>[];
      final c = containerWith(
        [_recording('wipe', 10, log)],
        quiescables: [RecordingQuiescable('counting', quiesceLog)],
        db: testDatabase(),
      );
      await markerPrefs.setBool('resetPending', true);
      await c
          .read(serverBindingRepositoryProvider)
          .ensureProvisional('http://a');
      await c.read(localResetServiceProvider).completePendingReset();
      expect(log, ['wipe']);
      expect(quiesceLog, isEmpty);
      expect(await c.read(serverBindingRepositoryProvider).current(), isNull);
      expect(markerPrefs.getBool('resetPending'), isNull);
    });

    test('a completion whose wipe fails keeps it', () async {
      final c = containerWith([_throwing(10, [])]);
      await markerPrefs.setBool('resetPending', true);
      await expectLater(
        c.read(localResetServiceProvider).completePendingReset(),
        throwsA(isA<LocalResetException>()),
      );
      expect(markerPrefs.getBool('resetPending'), isTrue);
    });

    // The app only ever saves `true`, so a marker of another type
    // still means a reset was started. It reads as pending, never as an
    // unreadable marker that stops every connect and sign-in.
    test('a marker of another type reads as pending, and finishing the '
        'reset clears it', () async {
      final log = <String>[];
      final c = containerWith([_recording('wipe', 10, log)]);
      await markerPrefs.setString('resetPending', 'x');
      final service = c.read(localResetServiceProvider);
      expect(await service.hasPendingReset(), isTrue);
      await service.completePendingReset();
      expect(log, ['wipe']);
      expect(markerPrefs.get('resetPending'), isNull);
      expect(await service.hasPendingReset(), isFalse);
    });

    test('a marker saved as false is not pending', () async {
      final c = containerWith([]);
      await markerPrefs.setBool('resetPending', false);
      expect(
        await c.read(localResetServiceProvider).hasPendingReset(),
        isFalse,
      );
    });
  });

  group('LocalResetService priority ordering', () {
    // Every reset fences first and saves the marker, so each scope has a
    // repository that only fences and mock preferences of its own; no quiesce
    // participants (these tests are about the wipe bands).
    setUp(() => SharedPreferences.setMockInitialValues({}));

    ProviderContainer orderScope(List<LocalResettable> registry) =>
        testContainer(
          offline: true,
          overrides: [
            serverBindingRepositoryProvider.overrideWithValue(_FenceOnly()),
            localQuiescablesProvider.overrideWithValue(const []),
            localResettablesProvider.overrideWithValue(registry),
          ],
        );

    test('runs resettables in strict descending priority order regardless of '
        'registration order', () async {
      final log = <String>[];
      // Deliberately shuffle insertion order so a naive iteration would
      // produce a different order than the priority sort.
      final registry = <LocalResettable>[
        _recording('caches', ResetPriority.clearCaches, log),
        _recording('audio', ResetPriority.stopBackgroundWork, log),
        _recording('transport', 0, log),
        _recording('files', ResetPriority.deleteFiles, log),
        _recording('downloads', ResetPriority.cancelInFlight, log),
        _recording('prefs', ResetPriority.clearPreferences, log),
        _recording('db', ResetPriority.wipeDatabase, log),
      ];

      final container = orderScope(registry);

      await container.read(localResetServiceProvider).reset();

      expect(log, <String>[
        'audio', // 100
        'downloads', // 80
        'files', // 60
        'caches', // 40
        'db', // 20
        'prefs', // 10
        'transport', // 0
      ]);
    });

    test('one failing resettable does not abort the rest, but reset surfaces '
        'the failure as a LocalResetException', () async {
      final log = <String>[];
      final container = orderScope(<LocalResettable>[
        _recording('first', 100, log),
        _throwing(50, log),
        _recording('last', 10, log),
      ]);

      Object? thrown;
      try {
        await container.read(localResetServiceProvider).reset();
      } catch (e) {
        thrown = e;
      }

      // Every step still ran.
      expect(log, ['first', 'threw', 'last']);
      // And the partial-reset condition was surfaced, not swallowed.
      expect(thrown, isA<LocalResetException>());
      final ex = thrown as LocalResetException;
      expect(ex.failures, hasLength(1));
      expect(ex.failures.single.error, isA<StateError>());
    });

    test(
      'multiple failing resettables are reported in one aggregate exception',
      () async {
        final log = <String>[];
        final container = orderScope(<LocalResettable>[
          _throwing(100, log),
          _recording('middle', 50, log),
          _throwing(10, log),
        ]);

        Object? thrown;
        try {
          await container.read(localResetServiceProvider).reset();
        } catch (e) {
          thrown = e;
        }

        expect(log, ['threw', 'middle', 'threw']);
        expect(thrown, isA<LocalResetException>());
        expect((thrown as LocalResetException).failures, hasLength(2));
      },
    );

    test('equal-priority resettables each run exactly once', () async {
      final log = <String>[];
      final container = orderScope(<LocalResettable>[
        _recording('a', 50, log),
        _recording('b', 50, log),
        _recording('c', 50, log),
      ]);

      await container.read(localResetServiceProvider).reset();

      // List.sort is not guaranteed stable in Dart: for ties any order is
      // acceptable, so the test asserts only that all three ran once.
      expect(log, hasLength(3));
      expect(log.toSet(), {'a', 'b', 'c'});
    });
  });

  // The default quiet order, read from the real wiring. Building the list
  // builds no participant's subsystem.
  test('the default quiesce participants, in order', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    expect(c.read(localQuiescablesProvider).map((q) => q.quiesceName), [
      'playback',
      'queue-warm',
      'listens',
      'preview',
      'history',
      'uploads',
      'delete-jobs',
      'owned-file-cleanup',
      'submissions',
    ]);
  });

  // The warm-up's debounce timers are quieted right after playback, so no
  // warm-up request leaves during or after the wipe. The timer is a fake one
  // (testWidgets); the reset runs for real.
  testWidgets('a warm-up scheduled before a reset sends nothing after the '
      'quiet step', (tester) async {
    var requests = 0;
    final api = testApiClient(
      'http://localhost:8000',
      MockClient((_) async {
        requests++;
        return http.Response('', 204);
      }),
    );
    SharedPreferences.setMockInitialValues({});
    final warm = QueueWarmService(queueRepo: _NoQueueRead(), apiClient: api);
    // The stubbed offline flag only keeps the reset from taking a revoker; a
    // fence that completes at once lets the real reset run in the fake-time
    // zone.
    final c = testContainer(
      offline: true,
      disposeAtEnd: false,
      overrides: [
        serverBindingRepositoryProvider.overrideWithValue(_FenceOnly()),
        queuePlayerProvider.overrideWith(_ResetQueuePlayer.new),
        queueWarmServiceProvider.overrideWithValue(warm),
        localResettablesProvider.overrideWithValue(const []),
      ],
    );
    c.read(queueWarmServiceProvider);
    // The warm-up is built here with no offline check of its own.
    warm.scheduleWarmUuids(['dl-1'], quality: '320');
    await tester.pump(const Duration(milliseconds: 100));

    await c.read(localResetServiceProvider).reset();
    await tester.pump(const Duration(milliseconds: 700));
    expect(requests, 0);

    warm.scheduleWarmUuids(['dl-2'], quality: '320');
    await tester.pump(const Duration(milliseconds: 700));
    expect(requests, 0, reason: 'no timer starts once quieted');

    c.dispose();
    warm.dispose();
  });

  test('quieting the warm-up never builds it', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await c
        .read(localQuiescablesProvider)
        .singleWhere((q) => q.quiesceName == 'queue-warm')
        .quiesce();
    expect(c.exists(queueWarmServiceProvider), isFalse);
  });

  group('LocalResetException', () {
    LocalResetFailure q() => LocalResetFailure(
      String,
      StateError('x'),
      StackTrace.empty,
      quiesce: true,
    );
    LocalResetFailure w([Object? participant]) => LocalResetFailure(
      String,
      StateError('x'),
      StackTrace.empty,
      participant: participant,
    );

    test('empty list: quiesce only, nothing kept', () {
      final e = LocalResetException([]);
      expect(e.quiesceOnly, isTrue);
      expect(e.wipeFailed, isFalse);
      expect(e.databaseKept, isFalse);
    });

    test('only quiesce failures', () {
      final e = LocalResetException([q(), q()]);
      expect(e.quiesceOnly, isTrue);
      expect(e.wipeFailed, isFalse);
      expect(e.databaseKept, isFalse);
    });

    test('a quiesce failure plus a non-quiesce one', () {
      final e = LocalResetException([q(), w(3)]);
      expect(e.quiesceOnly, isFalse);
      expect(e.wipeFailed, isTrue);
      expect(e.databaseKept, isFalse);
    });

    test('a database participant means the database was kept', () {
      final db = testDatabase();
      final e = LocalResetException([w(db)]);
      expect(e.databaseKept, isTrue);
      expect(e.wipeFailed, isTrue);
    });

    test('a non-quiesce failure of another participant keeps no database', () {
      final e = LocalResetException([w(3)]);
      expect(e.wipeFailed, isTrue);
      expect(e.databaseKept, isFalse);
    });
  });
}

/// The real preferences, except that removing [refuse] is refused (the
/// platform answers false, or throws when [throws]). Records every key asked
/// to be removed.
class _RefusingRemovePrefs implements SharedPreferences {
  _RefusingRemovePrefs(this._real, {required this.refuse, this.throws = false});
  final SharedPreferences _real;
  final String refuse;
  final bool throws;
  final removed = <String>[];
  @override
  Object? get(String key) => _real.get(key);
  @override
  bool? getBool(String key) => _real.getBool(key);
  @override
  Future<bool> setBool(String key, bool value) => _real.setBool(key, value);
  @override
  String? getString(String key) => _real.getString(key);
  @override
  Set<String> getKeys() => _real.getKeys();
  @override
  Future<bool> remove(String key) async {
    removed.add(key);
    if (key == refuse && throws) throw StateError('platform channel failed');
    return key == refuse ? false : _real.remove(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The real preferences, except that saving the reset marker is refused
/// (the platform answers false).
class _RefusingMarkerPrefs implements SharedPreferences {
  _RefusingMarkerPrefs(this._real);
  final SharedPreferences _real;
  bool refusedMarker = false;
  @override
  Object? get(String key) => _real.get(key);
  @override
  bool? getBool(String key) => _real.getBool(key);
  @override
  Future<bool> setBool(String key, bool value) async {
    if (key == LocalResetService.resetPendingKey) {
      refusedMarker = true;
      return false;
    }
    return _real.setBool(key, value);
  }

  @override
  String? getString(String key) => _real.getString(key);
  @override
  Set<String> getKeys() => _real.getKeys();
  @override
  Future<bool> remove(String key) => _real.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The warm-up's queue: never read by the download-driven warm-up.
class _NoQueueRead implements QueueRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}
