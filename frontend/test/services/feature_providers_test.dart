// One provider per feature, with provenance.
//  * `historyFeatureProvider` / `uploadsFeatureProvider` expose the typed
//    block of the scope's app info, or null when the server doesn't
//    advertise it (or advertises it malformed);
//  * a block read from the prefs-cached blob (offline, or the refresh
//    failed) is marked `fromCache`: the UI may still show the feature, but
//    the cached blob never enables a network action by itself; only a block
//    the server sent on this read is `fromCache: false`;
//  * the built-in default (cold offline, no cache) advertises no feature.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_container.dart';

const _blob = {
  'entities': <dynamic, dynamic>{},
  'history': {'version': 1},
  'uploads': {
    'version': 1,
    'limits': {'max_files_per_batch': 100, 'receives_per_device': 1},
  },
  'library_tools': {
    'version': 1,
    'server_delete': true,
    'duplicate_review': false,
  },
};

ProviderContainer _container({
  required bool offline,
  required http.Response Function() server,
}) => testContainer(
  api: testApiClient(
    'http://localhost:8000',
    MockClient((req) async => server()),
  ),
  offline: offline,
);

http.Response _ok() => http.Response(
  jsonEncode(_blob),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('online: the blocks the server sent now, not from the cache', () async {
    SharedPreferences.setMockInitialValues({});
    final c = _container(offline: false, server: _ok);

    final uploads = await readTestProvider(c, uploadsFeatureProvider);
    final history = await readTestProvider(c, historyFeatureProvider);

    expect(uploads!.fromCache, isFalse);
    expect(uploads.block.limits.maxFilesPerBatch, 100);
    expect(uploads.block.limits.receivesPerDevice, 1);
    expect(history!.fromCache, isFalse);
    expect(history.block.version, 1);
  });

  test(
    'offline: the cached blob shows the feature but is marked fromCache',
    () async {
      SharedPreferences.setMockInitialValues({
        'appInfo.cache': jsonEncode(_blob),
      });
      final c = _container(
        offline: true,
        server: () => throw StateError('offline: no request'),
      );

      final uploads = await readTestProvider(c, uploadsFeatureProvider);

      expect(uploads, isNotNull);
      expect(uploads!.fromCache, isTrue);
      expect(uploads.block.limits.maxFilesPerBatch, 100);
    },
  );

  test('a failed refresh falls back to the cache: fromCache', () async {
    SharedPreferences.setMockInitialValues({
      'appInfo.cache': jsonEncode(_blob),
    });
    final c = _container(offline: false, server: () => http.Response('x', 500));

    expect(
      (await readTestProvider(c, uploadsFeatureProvider))!.fromCache,
      isTrue,
    );
    expect((await readTestProvider(c, appInfoProvider)).fromCache, isTrue);
  });

  test(
    'cold offline without a cache: every feature is unknown, not absent',
    () async {
      SharedPreferences.setMockInitialValues({});
      final c = _container(
        offline: true,
        server: () => throw StateError('offline: no request'),
      );

      for (final provider in [
        historyFeatureProvider,
        uploadsFeatureProvider,
        integrationsFeatureProvider,
      ]) {
        c.listen(provider, (_, _) {});
        await expectLater(
          c.read(provider.future),
          throwsA(isA<FeatureInfoUnknown>()),
        );
      }
    },
  );

  test('no cache and a failed read: uploads and history are unknown', () async {
    SharedPreferences.setMockInitialValues({});
    final c = _container(offline: false, server: () => http.Response('x', 500));

    for (final provider in [
      historyFeatureProvider,
      uploadsFeatureProvider,
      integrationsFeatureProvider,
    ]) {
      c.listen(provider, (_, _) {});
      await expectLater(
        c.read(provider.future),
        throwsA(isA<FeatureInfoUnknown>()),
      );
    }
    expect(c.read(uploadsAdvertisedProvider), isFalse);
  });

  testWidgets('nothing known is not retried: the read runs exactly once', (
    tester,
  ) async {
    var runs = 0;
    final provider = advertisedFeatureProvider<HistoryFeature>((features) {
      runs++;
      return features.history;
    });
    final c = testContainer(
      overrides: [
        appInfoProvider.overrideWith(
          (ref) async => AppInfo.fromJson({
            'entities': <dynamic, dynamic>{},
          }).asBuiltInDefault(),
        ),
      ],
    );

    c.listen(provider, (_, _) {});
    // Long enough for several retries of an ordinary error to have run.
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));

    expect(runs, 1);
    expect(c.read(provider).error, isA<FeatureInfoUnknown>());
  });

  test(
    'a server without the blocks (or a malformed one) has no feature',
    () async {
      SharedPreferences.setMockInitialValues({});
      final c = _container(
        offline: false,
        server: () => http.Response(
          jsonEncode({
            'entities': <dynamic, dynamic>{},
            'uploads': {'version': 1}, // no limits object
          }),
          200,
        ),
      );

      expect(await readTestProvider(c, uploadsFeatureProvider), isNull);
      expect(await readTestProvider(c, historyFeatureProvider), isNull);
    },
  );

  test(
    'an overridden app info (tests, older code paths) is not a cache read',
    () async {
      final c = testContainer(
        overrides: [
          appInfoProvider.overrideWith(
            (ref) async => AppInfo.fromJson({
              'history': {'version': 1},
            }),
          ),
        ],
      );

      final history = await readTestProvider(c, historyFeatureProvider);
      expect(history!.fromCache, isFalse);
    },
  );

  // The library_tools provider pair, same provenance rules as uploads;
  // `featureForNetwork` gives network work only a block the server sent on this
  // read.
  group('library_tools', () {
    test('online: the block the server sent, not from the cache', () async {
      SharedPreferences.setMockInitialValues({});
      final c = _container(offline: false, server: _ok);

      final tools = await readTestProvider(c, libraryToolsFeatureProvider);

      expect(tools!.fromCache, isFalse);
      expect(tools.block.serverDelete, isTrue);
      expect(tools.block.duplicateReview, isFalse);
      expect(c.read(libraryToolsAdvertisedProvider), isTrue);
      expect(featureForNetwork(tools), same(tools.block));
    });

    test(
      'offline: the cached block is shown but never enables network work',
      () async {
        SharedPreferences.setMockInitialValues({
          'appInfo.cache': jsonEncode(_blob),
        });
        final c = _container(
          offline: true,
          server: () => throw StateError('offline: no request'),
        );

        final tools = await readTestProvider(c, libraryToolsFeatureProvider);

        expect(tools!.fromCache, isTrue);
        expect(c.read(libraryToolsAdvertisedProvider), isTrue);
        expect(featureForNetwork(tools), isNull);
      },
    );

    test(
      'a server without the block (or a malformed one): unavailable',
      () async {
        SharedPreferences.setMockInitialValues({});
        final c = _container(
          offline: false,
          server: () => http.Response(
            jsonEncode({
              'entities': <dynamic, dynamic>{},
              'history': {'version': 1},
              'library_tools': {'version': 1, 'server_delete': true},
            }),
            200,
          ),
        );

        expect(await readTestProvider(c, libraryToolsFeatureProvider), isNull);
        expect(c.read(libraryToolsAdvertisedProvider), isFalse);
        expect(featureForNetwork<LibraryToolsFeature>(null), isNull);
        expect(await readTestProvider(c, historyFeatureProvider), isNotNull);
      },
    );

    // With no cached blob, a failed (or impossible) server-info read knows
    // nothing about the server: library tools are unknown, never "not offered"
    // (unknown is not absent).
    test('no cache and a failed read: unknown, not absent', () async {
      SharedPreferences.setMockInitialValues({});
      final c = _container(
        offline: false,
        server: () => http.Response('x', 500),
      );
      c.listen(libraryToolsFeatureProvider, (_, _) {});
      await expectLater(
        c.read(libraryToolsFeatureProvider.future),
        throwsA(isA<FeatureInfoUnknown>()),
      );
      expect(c.read(libraryToolsAdvertisedProvider), isFalse);
    });

    test('cold offline without a cache: unknown, not absent', () async {
      SharedPreferences.setMockInitialValues({});
      final c = _container(
        offline: true,
        server: () => throw StateError('offline: no request'),
      );
      c.listen(libraryToolsFeatureProvider, (_, _) {});
      await expectLater(
        c.read(libraryToolsFeatureProvider.future),
        throwsA(isA<FeatureInfoUnknown>()),
      );
    });

    test('a cached answer without the block stays absent after a failed '
        'read', () async {
      SharedPreferences.setMockInitialValues({
        'appInfo.cache': jsonEncode({'entities': <dynamic, dynamic>{}}),
      });
      final c = _container(
        offline: false,
        server: () => http.Response('x', 500),
      );
      expect(await readTestProvider(c, libraryToolsFeatureProvider), isNull);
    });
  });

  group('readFeature', () {
    // A reader the way a background wiring holds one: a closure over the
    // scope's ref that is called later.
    Provider<Future<AdvertisedFeature<UploadsFeature>?> Function()> reader(
      FutureProvider<AdvertisedFeature<UploadsFeature>?> target,
    ) => Provider(
      (ref) =>
          () => readFeature(ref, target),
    );

    const uploads = AdvertisedFeature(
      UploadsFeature(version: 1),
      fromCache: false,
    );

    test(
      'returns the provider\'s value, and null for an absent block',
      () async {
        final present = testContainer(
          overrides: [
            uploadsFeatureProvider.overrideWith((ref) async => uploads),
          ],
        );
        final read = present.read(reader(uploadsFeatureProvider));
        expect(await read(), same(uploads));

        final absent = testContainer(
          overrides: [uploadsFeatureProvider.overrideWith((ref) async => null)],
        );
        expect(await absent.read(reader(uploadsFeatureProvider))(), isNull);
      },
    );

    test('an error becomes FeatureUnread carrying the cause', () async {
      final c = testContainer(
        overrides: [
          uploadsFeatureProvider.overrideWith(
            (ref) async => throw const FeatureInfoUnknown(),
          ),
        ],
      );
      final read = c.read(reader(uploadsFeatureProvider));
      await expectLater(
        read(),
        throwsA(
          isA<FeatureUnread>().having(
            (e) => e.cause,
            'cause',
            isA<FeatureInfoUnknown>(),
          ),
        ),
      );
    });

    testWidgets('a read longer than 10 seconds becomes FeatureUnread', (
      tester,
    ) async {
      final never = Completer<AdvertisedFeature<UploadsFeature>?>();
      final c = testContainer(
        overrides: [uploadsFeatureProvider.overrideWith((ref) => never.future)],
      );
      final read = c.read(reader(uploadsFeatureProvider));
      Object? outcome;
      var done = false;
      unawaited(
        read().then<void>(
          (v) {
            outcome = v;
            done = true;
          },
          onError: (Object e) {
            outcome = e;
            done = true;
          },
        ),
      );
      await tester.pump(const Duration(seconds: 9));
      expect(done, isFalse, reason: 'still inside the bound');
      await tester.pump(const Duration(seconds: 2));
      expect(done, isTrue);
      expect(outcome, isA<FeatureUnread>());
      expect((outcome! as FeatureUnread).cause, isA<TimeoutException>());
    });
  });
}
