import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

ApiClient api = testApiClient(
  '',
  MockClient((_) async => fail('unexpected request')),
);

/// The connection of a session scope, verified for good (the backend
/// reconcile is a gated network runner).
const _verified = BindingVerified(token: 'bind', instanceId: 'inst-1');

/// A session scope over [prefs] and the current [api], with a verified
/// connection and no database.
ProviderContainer _containerWith(
  SharedPreferences prefs, {
  ServerBindingGate? gate,
  List<Override> extra = const [],
  bool disposeAtEnd = true,
}) => testContainer(
  api: api,
  gate: gate ?? FixedGate(_verified),
  disposeAtEnd: disposeAtEnd,
  overrides: [
    sharedPreferencesProvider.overrideWith((_) async => prefs),
    // Signed in only when a server is configured ("no server" = signed
    // out).
    if (api.baseUrl.isNotEmpty) ...signedInOverrides,
    ...extra,
  ],
);

/// A gate that signals when the reconcile asks it for a verified
/// connection, then forwards to [inner].
class _EnteredGate extends Fake implements ServerBindingGate {
  _EnteredGate(this.inner);
  final ServerBindingGate inner;
  final entered = Completer<void>();

  @override
  Future<String> awaitVerified() {
    if (!entered.isCompleted) entered.complete();
    return inner.awaitVerified();
  }
}

/// The real notifier, whose build future is kept as it is returned.
class _BuildCapturingSettings extends SettingsNotifier {
  Future<AppSettings>? built;

  @override
  Future<AppSettings> build() => built = super.build();
}

/// The reset lifecycle with a generation the test moves (a reset started).
class _Resets extends LocalResetService {
  _Resets(super.ref);
  int gen = 0;
  @override
  int get generation => gen;
}

/// The look and effects settings in one list: theme, rain, reduce motion,
/// battery saver, cover style.
List<Object> _look(AppSettings s) => [
  s.theme,
  s.rain,
  s.reduceMotion,
  s.batterySaver,
  s.coverStyle,
];

const _defaultLook = <Object>[
  AppThemeChoice.dark,
  true,
  false,
  false,
  CoverStyle.mutedColors,
];

const _otherLook = <Object>[
  AppThemeChoice.light,
  false,
  true,
  true,
  CoverStyle.plain,
];

/// [_otherLook] as stored, in the same order.
const _otherStored = <String, Object>{
  'settings.theme': 'light',
  'settings.rain': false,
  'settings.reduceMotion': true,
  'settings.batterySaver': true,
  'settings.coverStyle': 'plain',
};

/// What a new notifier on [prefs] loads.
Future<AppSettings> _reload(SharedPreferences prefs) =>
    _containerWith(prefs).read(settingsProvider.future);

void main() {
  setUp(() {
    // Reset the client so cross-test state doesn't bleed.
    api = testApiClient(
      '',
      MockClient((_) async => fail('unexpected request')),
    );
    SharedPreferences.setMockInitialValues({});
  });

  test('build returns original/original on first launch', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    final settings = await container.read(settingsProvider.future);
    expect(settings.streamQuality, originalQuality);
    expect(settings.downloadQuality, originalQuality);
  });

  test('build hydrates from SharedPreferences', () async {
    SharedPreferences.setMockInitialValues({
      'settings.streamQuality': '256',
      'settings.downloadQuality': '320',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    final settings = await container.read(settingsProvider.future);
    expect(settings.streamQuality, '256');
    expect(settings.downloadQuality, '320');
  });

  test(
    'build falls back to original for stale/invalid stored values',
    () async {
      SharedPreferences.setMockInitialValues({
        'settings.streamQuality': 'lossless-DSD',
        'settings.downloadQuality': '500',
      });
      final prefs = await SharedPreferences.getInstance();
      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      final settings = await container.read(settingsProvider.future);
      expect(settings.streamQuality, originalQuality);
      expect(settings.downloadQuality, originalQuality);
    },
  );

  test('setStreamQualityFull clears any temporary override', () async {
    final prefs = await SharedPreferences.getInstance();
    api = testApiClient(
      'http://localhost:8000',
      MockClient((_) async => http.Response('{}', 200)),
    );
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    container.read(settingsProvider.notifier).setStreamQualityTemporary('128');
    expect(container.read(settingsProvider).value!.streamQuality, '128');

    await container.read(settingsProvider.notifier).setStreamQualityFull('256');
    expect(container.read(settingsProvider).value!.streamQuality, '256');
    expect(
      container.read(settingsProvider).value!.temporaryStreamQuality,
      isNull,
    );
  });

  test('setStreamQualityTemporary does not persist', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    container.read(settingsProvider.notifier).setStreamQualityTemporary('320');

    // streamQuality reflects temporary value.
    expect(container.read(settingsProvider).value!.streamQuality, '320');
    // But SharedPreferences was not touched.
    expect(prefs.getString('settings.streamQuality'), isNull);
    expect(
      container.read(settingsProvider).value!.streamQualityChangeKind,
      QualityChangeKind.temporary,
    );
  });

  test('setStreamQualityTemporary overrides persisted quality', () async {
    SharedPreferences.setMockInitialValues({'settings.streamQuality': '256'});
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    expect(container.read(streamQualityProvider), '256');

    container.read(settingsProvider.notifier).setStreamQualityTemporary('128');
    expect(container.read(streamQualityProvider), '128');
  });

  test('setDownloadQuality persists and updates state', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    await container.read(settingsProvider.notifier).setDownloadQuality('128');

    expect(prefs.getString('settings.downloadQuality'), '128');
    expect(container.read(settingsProvider).value!.downloadQuality, '128');
  });

  test('notifyStaleDownloads defaults to true', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    final settings = await container.read(settingsProvider.future);
    expect(settings.notifyStaleDownloads, isTrue);
  });

  test('setNotifyStaleDownloads persists and updates state', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    await container
        .read(settingsProvider.notifier)
        .setNotifyStaleDownloads(false);

    expect(prefs.getBool('settings.notifyStaleDownloads'), false);
    expect(
      container.read(settingsProvider).value!.notifyStaleDownloads,
      isFalse,
    );
  });

  test('importWithoutReview is false by default', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    final settings = await container.read(settingsProvider.future);
    expect(settings.importWithoutReview, isFalse);
  });

  test('setImportWithoutReview is kept across a new notifier on the same '
      'preferences', () async {
    final prefs = await SharedPreferences.getInstance();
    final first = _containerWith(prefs);
    addTearDown(first.dispose);
    await first.read(settingsProvider.future);

    await first.read(settingsProvider.notifier).setImportWithoutReview(true);

    expect(prefs.getBool('uploads.import_without_review'), true);
    expect(first.read(settingsProvider).value!.importWithoutReview, isTrue);
    final second = _containerWith(prefs);
    addTearDown(second.dispose);
    expect(
      (await second.read(settingsProvider.future)).importWithoutReview,
      isTrue,
    );

    await second.read(settingsProvider.notifier).setImportWithoutReview(false);
    final third = _containerWith(prefs);
    addTearDown(third.dispose);
    expect(
      (await third.read(settingsProvider.future)).importWithoutReview,
      isFalse,
    );
  });

  test('setStreamQualityFull rejects invalid values', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    expect(
      () => container
          .read(settingsProvider.notifier)
          .setStreamQualityFull('hi-res'),
      throwsArgumentError,
    );
  });

  test('setStreamQualityTemporary rejects invalid values', () async {
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    expect(
      () => container
          .read(settingsProvider.notifier)
          .setStreamQualityTemporary('hi-res'),
      throwsArgumentError,
    );
  });

  test(
    'streamQualityProvider returns original while settings are loading',
    () async {
      final container = ProviderContainer(
        overrides: [
          // Never resolves — simulates loading state.
          sharedPreferencesProvider.overrideWith(
            (_) => Completer<SharedPreferences>().future,
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(streamQualityProvider), originalQuality);
      expect(container.read(downloadQualityProvider), originalQuality);
    },
  );

  test('streamQualityProvider reflects loaded settings', () async {
    SharedPreferences.setMockInitialValues({
      'settings.streamQuality': '256',
      'settings.downloadQuality': '320',
    });
    final prefs = await SharedPreferences.getInstance();
    final container = _containerWith(prefs);
    addTearDown(container.dispose);

    await container.read(settingsProvider.future);
    expect(container.read(streamQualityProvider), '256');
    expect(container.read(downloadQualityProvider), '320');
  });

  group('setStreamQualityFull backend-first persistence', () {
    // A refused default is not shown as the default.
    test('PUT failure: the old default stays, prefs NOT written, the call '
        'throws', () async {
      // Pref starts at 256; user picks 128 but the backend PUT fails.
      SharedPreferences.setMockInitialValues({'settings.streamQuality': '256'});
      final prefs = await SharedPreferences.getInstance();
      // GET (build-time sync) returns 256; PUT 500s on every retry.
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          if (req.method == 'PUT') {
            return http.Response('boom', 500);
          }
          return http.Response(
            jsonEncode({'quality': '256'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      await container.read(settingsProvider.future);
      await expectLater(
        container.read(settingsProvider.notifier).setStreamQualityFull('128'),
        throwsA(anything),
      );

      // In memory: the old default, not the refused one ...
      expect(container.read(settingsProvider).value!.streamQuality, '256');
      expect(
        container.read(settingsProvider).value!.persistedStreamQuality,
        '256',
      );
      // ... and the pref is unchanged (still the pre-call value).
      expect(prefs.getString('settings.streamQuality'), '256');
    });

    test('PUT success: prefs are written and state updates', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final puts = <http.Request>[];
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          if (req.method == 'PUT') {
            puts.add(req);
            return http.Response('{}', 200);
          }
          return http.Response(
            jsonEncode({'quality': originalQuality}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      await container.read(settingsProvider.future);
      await container
          .read(settingsProvider.notifier)
          .setStreamQualityFull('320');

      expect(prefs.getString('settings.streamQuality'), '320');
      expect(container.read(settingsProvider).value!.streamQuality, '320');
      expect(puts.single.url.path, '/settings/quality');
      expect(jsonDecode(puts.single.body), {'quality': '320'});
      expect(
        container.read(settingsProvider).value!.streamQualityChangeKind,
        QualityChangeKind.full,
      );
    });
  });

  group('build publishes local prefs then reconciles backend', () {
    http.Response qualityResponse(String quality) => http.Response(
      jsonEncode({'quality': quality}),
      200,
      headers: {'content-type': 'application/json'},
    );

    testWidgets(
      'build returns local prefs immediately, before backend resolves',
      (tester) async {
        // Local pref is "256"; backend will eventually say "128".
        SharedPreferences.setMockInitialValues({
          'settings.streamQuality': '256',
        });
        final prefs = await SharedPreferences.getInstance();
        final getEntered = Completer<void>();
        final getCompleter = Completer<http.Response>();
        api = testApiClient(
          'http://localhost:8000',
          MockClient((_) {
            getEntered.complete();
            return getCompleter.future;
          }),
        );

        final container = _containerWith(prefs);
        addTearDown(container.dispose);

        // build() must NOT wait on the GET — the local pref is published
        // immediately, so downstream providers don't sit on `original`.
        final built = container.read(settingsProvider.future);
        await getEntered.future;
        expect(
          container.read(settingsProvider).hasValue,
          isTrue,
          reason: 'build() returned before its GET was answered',
        );
        final settings = await built;
        expect(settings.streamQuality, '256');
        expect(container.read(streamQualityProvider), '256');
        expect(container.read(downloadQualityProvider), originalQuality);

        // Release the GET; the reconcile then updates state to the backend
        // value.
        getCompleter.complete(qualityResponse('128'));
        await container.read(settingsProvider.notifier).debugBackendSyncDone;
        expect(container.read(settingsProvider).value!.streamQuality, '128');
        expect(prefs.getString('settings.streamQuality'), '128');
        // Riverpod refreshes the dependent providers on a zero-delay timer.
        await tester.pump(Duration.zero);
      },
    );

    // The reconcile reads the server's
    // setting, so it waits for a verified connection: never adopt another
    // server's value before the binding check.
    test('the backend reconcile waits for a verified connection', () async {
      SharedPreferences.setMockInitialValues({'settings.streamQuality': '256'});
      final prefs = await SharedPreferences.getInstance();
      var requests = 0;
      final getEntered = Completer<void>();
      api = testApiClient(
        'http://localhost:8000',
        MockClient((_) async {
          requests++;
          if (!getEntered.isCompleted) getEntered.complete();
          return qualityResponse('128');
        }),
      );
      final db = testDatabase();
      await seedTestBinding(db);
      final controlled = ControlledGate(db);
      addTearDown(controlled.dispose);
      final gate = _EnteredGate(controlled.gate);
      final container = testContainer(
        db: db,
        api: api,
        gate: gate,
        overrides: [
          sharedPreferencesProvider.overrideWith((_) async => prefs),
          ...signedInOverrides,
        ],
      );

      await container.read(settingsProvider.future);
      // The reconcile asks for a verified connection, or (wrongly) sends
      // its GET first.
      await Future.any([gate.entered.future, getEntered.future]);
      expect(requests, 0, reason: 'no request before verification');
      expect(container.read(settingsProvider).value!.streamQuality, '256');

      await verifyGate(
        controlled,
        url: 'http://localhost:8000',
        instanceId: 'inst-1',
      );
      await container.read(settingsProvider.notifier).debugBackendSyncDone;
      expect(requests, 1);
      expect(container.read(settingsProvider).value!.streamQuality, '128');
    });

    test(
      'backend reconcile leaves streamQualityChangeKind null (no rebuild)',
      () async {
        // A silent backend sync must not look like a user change-kind, or the
        // QueuePlayer would rebuild the whole playlist on startup.
        SharedPreferences.setMockInitialValues({
          'settings.streamQuality': '256',
        });
        final prefs = await SharedPreferences.getInstance();
        api = testApiClient(
          'http://localhost:8000',
          MockClient((_) async => qualityResponse('128')),
        );

        final container = _containerWith(prefs);
        addTearDown(container.dispose);

        await container.read(settingsProvider.future);
        await container.read(settingsProvider.notifier).debugBackendSyncDone;

        expect(container.read(settingsProvider).value!.streamQuality, '128');
        expect(
          container.read(settingsProvider).value!.streamQualityChangeKind,
          isNull,
        );
      },
    );

    testWidgets('backend timeout leaves AppSettings on the cached pref, not '
        'loading', (tester) async {
      SharedPreferences.setMockInitialValues({'settings.streamQuality': '320'});
      final prefs = await SharedPreferences.getInstance();
      final originalSyncTimeout = SettingsNotifier.backendSyncTimeout;
      addTearDown(
        () => SettingsNotifier.backendSyncTimeout = originalSyncTimeout,
      );
      // MockClient hangs forever — the per-attempt timeout in the
      // RetryPolicy must kick in.
      var requests = 0;
      final getEntered = Completer<void>();
      api = testApiClient(
        'http://localhost:8000',
        MockClient((_) {
          requests++;
          getEntered.complete();
          return Completer<http.Response>().future;
        }),
      );
      SettingsNotifier.backendSyncTimeout = const Duration(milliseconds: 50);

      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      final settings = await container.read(settingsProvider.future);
      expect(settings.streamQuality, '320');
      await getEntered.future;
      expect(container.read(settingsProvider).value!.streamQuality, '320');
      var finished = false;
      unawaited(
        container
            .read(settingsProvider.notifier)
            .debugBackendSyncDone
            .then((_) => finished = true),
      );
      await tester.pump(const Duration(milliseconds: 49));
      expect(finished, isFalse, reason: 'the attempt is within its deadline');
      // After the timeout fires the reconcile completes — the AsyncValue
      // must not be left in AsyncLoading.
      await tester.pump(const Duration(milliseconds: 1));
      expect(finished, isTrue, reason: 'the deadline ended the attempt');
      expect(requests, 1);
      expect(container.read(settingsProvider).hasValue, isTrue);
      expect(container.read(settingsProvider).value!.streamQuality, '320');
    });

    test('backend network failure leaves cached pref in place', () async {
      SharedPreferences.setMockInitialValues({'settings.streamQuality': '256'});
      final prefs = await SharedPreferences.getInstance();
      api = testApiClient(
        'http://localhost:8000',
        MockClient((_) async => throw Exception('network error')),
      );

      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      final settings = await container.read(settingsProvider.future);
      expect(settings.streamQuality, '256');
      await container.read(settingsProvider.notifier).debugBackendSyncDone;
      expect(container.read(settingsProvider).value!.streamQuality, '256');
    });

    test('backend returns invalid quality → local value kept', () async {
      SharedPreferences.setMockInitialValues({'settings.streamQuality': '256'});
      final prefs = await SharedPreferences.getInstance();
      api = testApiClient(
        'http://localhost:8000',
        MockClient(
          (_) async => http.Response(
            jsonEncode({'quality': '999'}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      await container.read(settingsProvider.future);
      await container.read(settingsProvider.notifier).debugBackendSyncDone;
      expect(container.read(settingsProvider).value!.streamQuality, '256');
    });

    test(
      'no server URL configured → no HTTP request made, local value kept',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        var requestCount = 0;
        api = testApiClient(
          '',
          MockClient((_) async {
            requestCount++;
            return qualityResponse('128');
          }),
        );

        final container = _containerWith(prefs);
        addTearDown(container.dispose);

        final settings = await container.read(settingsProvider.future);
        await container.read(settingsProvider.notifier).debugBackendSyncDone;

        expect(requestCount, 0);
        expect(settings.streamQuality, originalQuality);
      },
    );

    testWidgets('late backend reconcile does not clobber concurrent user '
        'choice', (tester) async {
      SharedPreferences.setMockInitialValues({'settings.streamQuality': '256'});
      final prefs = await SharedPreferences.getInstance();

      final getEntered = Completer<void>();
      final getCompleter = Completer<http.Response>();
      api = testApiClient(
        'http://localhost:8000',
        MockClient((req) async {
          if (req.method == 'PUT') return http.Response('{}', 200);
          getEntered.complete();
          return getCompleter.future;
        }),
      );

      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      // build() publishes local prefs immediately.
      final settings = await container.read(settingsProvider.future);
      expect(settings.streamQuality, '256');
      await getEntered.future; // the GET is in flight

      // User picks "128" before the build-time GET resolves.
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setStreamQualityFull('128');
      expect(container.read(settingsProvider).value!.streamQuality, '128');

      // The build-time GET finally returns the OLD server value ("256").
      getCompleter.complete(qualityResponse('256'));
      await notifier.debugBackendSyncDone;

      // The user's choice survives — the reconcile detects the in-memory
      // persistedStreamQuality moved off `initial` and aborts.
      expect(container.read(settingsProvider).value!.streamQuality, '128');
    });

    // The stored value is read at the next start, so
    // a late answer must not overwrite it after the user chose, after a
    // reset wiped the prefs, or once the notifier is gone.
    group('a late backend answer writes nothing to the prefs', () {
      late Completer<void> getEntered;
      late Completer<http.Response> getCompleter;

      /// Holds the GET (signalling its entry) and answers a PUT at once.
      /// Called in the test body, so that what it makes belongs to the
      /// test's fake-time zone.
      void holdGet() {
        getEntered = Completer<void>();
        getCompleter = Completer<http.Response>();
        api = testApiClient(
          'http://localhost:8000',
          MockClient((req) async {
            if (req.method == 'PUT') return http.Response('{}', 200);
            getEntered.complete();
            return getCompleter.future;
          }),
        );
      }

      testWidgets('when the user chose meanwhile', (tester) async {
        holdGet();
        SharedPreferences.setMockInitialValues({
          'settings.streamQuality': '256',
        });
        final prefs = await SharedPreferences.getInstance();
        final container = _containerWith(prefs);
        addTearDown(container.dispose);
        await container.read(settingsProvider.future);
        final notifier = container.read(settingsProvider.notifier);
        await getEntered.future; // the GET is in flight
        await notifier.setStreamQualityFull('128');
        expect(prefs.getString('settings.streamQuality'), '128');

        getCompleter.complete(qualityResponse('256'));
        await notifier.debugBackendSyncDone;
        expect(
          prefs.getString('settings.streamQuality'),
          '128',
          reason: "the next start must read the user's choice",
        );
      });

      testWidgets('when a reset happened meanwhile', (tester) async {
        holdGet();
        final prefs = await SharedPreferences.getInstance();
        late _Resets resets;
        final container = _containerWith(
          prefs,
          extra: [
            localResetServiceProvider.overrideWith(
              (ref) => resets = _Resets(ref),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(localResetServiceProvider);
        await container.read(settingsProvider.future);
        final notifier = container.read(settingsProvider.notifier);
        await getEntered.future; // the GET is in flight

        resets.gen++; // a reset starts and wipes the prefs
        await prefs.clear();
        getCompleter.complete(qualityResponse('256'));
        await notifier.debugBackendSyncDone;
        expect(
          prefs.getString('settings.streamQuality'),
          isNull,
          reason: "the old server's quality must not survive the reset",
        );
      });

      // The same rule for "Set as default": its PUT
      // answered after a reset (Disconnect wiped the prefs) writes nothing.
      testWidgets('a Set as default answered after a reset writes nothing', (
        tester,
      ) async {
        holdGet();
        final putEntered = Completer<void>();
        final putCompleter = Completer<http.Response>();
        api = testApiClient(
          'http://localhost:8000',
          MockClient((req) async {
            if (req.method == 'PUT') {
              putEntered.complete();
              return putCompleter.future;
            }
            return getCompleter.future;
          }),
        );
        final prefs = await SharedPreferences.getInstance();
        late _Resets resets;
        final container = _containerWith(
          prefs,
          extra: [
            localResetServiceProvider.overrideWith(
              (ref) => resets = _Resets(ref),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.read(localResetServiceProvider);
        await container.read(settingsProvider.future);
        final notifier = container.read(settingsProvider.notifier);
        final before = container.read(settingsProvider).value!;
        final set = notifier.setStreamQualityFull('128');
        await putEntered.future; // the PUT is in flight

        resets.gen++; // a reset starts and wipes the prefs
        await prefs.clear();
        putCompleter.complete(http.Response('{}', 200));
        await set;
        expect(
          prefs.getString('settings.streamQuality'),
          isNull,
          reason: "the old server's quality must not survive the reset",
        );
        expect(
          container.read(settingsProvider).value!.persistedStreamQuality,
          before.persistedStreamQuality,
        );
        getCompleter.complete(qualityResponse(originalQuality));
        await notifier.debugBackendSyncDone;
      });

      testWidgets('when the notifier is gone', (tester) async {
        holdGet();
        final prefs = await SharedPreferences.getInstance();
        final container = _containerWith(prefs, disposeAtEnd: false);
        await container.read(settingsProvider.future);
        final done = container
            .read(settingsProvider.notifier)
            .debugBackendSyncDone;
        await getEntered.future; // the GET is in flight
        container.dispose();

        getCompleter.complete(qualityResponse(originalQuality));
        await done;
        expect(prefs.getString('settings.streamQuality'), isNull);
      });
    });

    testWidgets('streamQualityProvider reflects local pref before backend '
        'resolves', (tester) async {
      SharedPreferences.setMockInitialValues({
        'settings.streamQuality': '256',
        'settings.downloadQuality': '320',
      });
      final prefs = await SharedPreferences.getInstance();
      final getEntered = Completer<void>();
      final getCompleter = Completer<http.Response>();
      api = testApiClient(
        'http://localhost:8000',
        MockClient((_) {
          getEntered.complete();
          return getCompleter.future;
        }),
      );

      final container = _containerWith(prefs);
      addTearDown(container.dispose);

      await container.read(settingsProvider.future);
      await getEntered.future;
      // Backend still hanging — the providers must already reflect the
      // cached prefs, not the `original` fallback.
      expect(container.read(streamQualityProvider), '256');
      expect(container.read(downloadQualityProvider), '320');

      getCompleter.complete(
        http.Response(
          jsonEncode({'quality': '192'}),
          200,
          headers: {'content-type': 'application/json'},
        ),
      );
      await container.read(settingsProvider.notifier).debugBackendSyncDone;
      expect(container.read(streamQualityProvider), '192');
      // Download quality is local-only — unaffected by the backend sync.
      expect(container.read(downloadQualityProvider), '320');
      // Riverpod refreshes the dependent providers on a zero-delay timer.
      await tester.pump(Duration.zero);
    });
  });

  test(
    'a container disposed before the reconcile runs throws nothing',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final errors = <Object>[];
      // Completed from the guarded zone on either outcome.
      final finished = Completer<void>();
      unawaited(
        runZonedGuarded(() async {
          try {
            late _BuildCapturingSettings notifier;
            final container = _containerWith(
              prefs,
              disposeAtEnd: false,
              extra: [
                settingsProvider.overrideWith(
                  () => notifier = _BuildCapturingSettings(),
                ),
              ],
            );
            // The preferences are loaded already, so build only waits one turn
            // and then starts the reconcile on a container that is gone.
            await container.read(sharedPreferencesProvider.future);
            container.read(settingsProvider.notifier);
            final built = notifier.built!;
            container.dispose();
            await built;
            await notifier.debugBackendSyncDone;
          } catch (e) {
            errors.add(e);
          } finally {
            finished.complete();
          }
        }, (e, _) => errors.add(e)),
      );
      await finished.future;
      expect(errors, isEmpty);
    },
  );

  group('look and effects settings', () {
    test('every new setting has its default when nothing is stored', () async {
      final prefs = await SharedPreferences.getInstance();

      expect(_look(await _reload(prefs)), _defaultLook);
    });

    test(
      'each new setting has its default when only its key is absent',
      () async {
        var index = 0;
        for (final absent in _otherStored.keys) {
          SharedPreferences.setMockInitialValues(
            {..._otherStored}..remove(absent),
          );
          final prefs = await SharedPreferences.getInstance();

          final expected = [..._otherLook]..[index] = _defaultLook[index];
          expect(_look(await _reload(prefs)), expected, reason: absent);
          index++;
        }
      },
    );

    test('an unknown stored theme or cover style reads the default', () async {
      SharedPreferences.setMockInitialValues({
        'settings.theme': 'sepia',
        'settings.coverStyle': 'oil',
        'settings.rain': false,
      });
      final prefs = await SharedPreferences.getInstance();

      final settings = await _reload(prefs);
      expect(settings.theme, AppThemeChoice.dark);
      expect(settings.coverStyle, CoverStyle.mutedColors);
      expect(settings.rain, isFalse);
    });

    test('each new setter stores its value and updates state', () async {
      final prefs = await SharedPreferences.getInstance();
      final container = _containerWith(prefs);
      await container.read(settingsProvider.future);
      final notifier = container.read(settingsProvider.notifier);

      await notifier.setTheme(AppThemeChoice.light);
      await notifier.setRain(false);
      await notifier.setReduceMotion(true);
      await notifier.setBatterySaver(true);
      await notifier.setCoverStyle(CoverStyle.plain);

      expect(_look(container.read(settingsProvider).value!), _otherLook);
      for (final MapEntry(:key, :value) in _otherStored.entries) {
        expect(prefs.get(key), value, reason: key);
      }
      expect(_look(await _reload(prefs)), _otherLook);
    });

    test('a new setting can be set back to its default', () async {
      SharedPreferences.setMockInitialValues(_otherStored);
      final prefs = await SharedPreferences.getInstance();
      final container = _containerWith(prefs);
      await container.read(settingsProvider.future);
      final notifier = container.read(settingsProvider.notifier);

      await notifier.setTheme(AppThemeChoice.dark);
      await notifier.setRain(true);
      await notifier.setReduceMotion(false);
      await notifier.setBatterySaver(false);
      await notifier.setCoverStyle(CoverStyle.mutedColors);

      expect(_look(container.read(settingsProvider).value!), _defaultLook);
      expect(_look(await _reload(prefs)), _defaultLook);
    });

    test('every theme and cover style is read back after it is set', () async {
      final prefs = await SharedPreferences.getInstance();
      final container = _containerWith(prefs);
      await container.read(settingsProvider.future);
      final notifier = container.read(settingsProvider.notifier);

      for (final theme in AppThemeChoice.values) {
        await notifier.setTheme(theme);
        expect(prefs.getString('settings.theme'), theme.name);
        expect((await _reload(prefs)).theme, theme);
      }
      for (final style in CoverStyle.values) {
        await notifier.setCoverStyle(style);
        expect(prefs.getString('settings.coverStyle'), style.name);
        expect((await _reload(prefs)).coverStyle, style);
      }
    });

    test('changing other settings keeps the new ones', () async {
      SharedPreferences.setMockInitialValues(_otherStored);
      final prefs = await SharedPreferences.getInstance();
      final container = _containerWith(prefs);
      await container.read(settingsProvider.future);
      final notifier = container.read(settingsProvider.notifier);

      await notifier.setDownloadQuality('128');
      await notifier.setNotifyStaleDownloads(false);
      await notifier.setImportWithoutReview(true);
      notifier.setStreamQualityTemporary('320');

      expect(_look(container.read(settingsProvider).value!), _otherLook);
    });

    test('the backend reconcile keeps the new settings', () async {
      SharedPreferences.setMockInitialValues(_otherStored);
      final prefs = await SharedPreferences.getInstance();
      api = testApiClient(
        'http://localhost:8000',
        MockClient((_) async => http.Response('{"quality":"256"}', 200)),
      );
      final container = _containerWith(prefs);
      await container.read(settingsProvider.future);
      await container.read(settingsProvider.notifier).debugBackendSyncDone;

      final settings = container.read(settingsProvider).value!;
      expect(settings.streamQuality, '256');
      expect(_look(settings), _otherLook);
    });

    test('settings that differ in one new setting are not equal', () {
      AppSettings make({
        AppThemeChoice theme = AppThemeChoice.dark,
        bool rain = true,
        bool reduceMotion = false,
        bool batterySaver = false,
        CoverStyle coverStyle = CoverStyle.mutedColors,
      }) => AppSettings(
        persistedStreamQuality: originalQuality,
        downloadQuality: originalQuality,
        theme: theme,
        rain: rain,
        reduceMotion: reduceMotion,
        batterySaver: batterySaver,
        coverStyle: coverStyle,
      );

      expect(make(), make());
      expect(make().hashCode, make().hashCode);
      for (final changed in [
        make(theme: AppThemeChoice.light),
        make(rain: false),
        make(reduceMotion: true),
        make(batterySaver: true),
        make(coverStyle: CoverStyle.themeInks),
      ]) {
        expect(changed, isNot(make()));
      }
    });
  });
}
