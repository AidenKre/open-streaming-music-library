// One provider per feature, with provenance.
//  * each provider exposes its typed block of the scope's app info, or null
//    when the server doesn't advertise it (or advertises it malformed);
//  * a block read from the prefs-cached blob (offline, or the refresh
//    failed) is marked `fromCache`: the UI may still show the feature, but
//    `featureForNetwork` refuses it, so a cached block never starts network
//    work;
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
  'history': {'version': 2},
  'uploads': {
    'version': 1,
    'limits': {'max_files_per_batch': 100, 'receives_per_device': 1},
  },
  'library_tools': {
    'version': 1,
    'server_delete': true,
    'duplicate_review': false,
  },
  'integrations': {
    'version': 1,
    'lastfm': {'available': true},
  },
};

final _features = [
  historyFeatureProvider,
  uploadsFeatureProvider,
  libraryToolsFeatureProvider,
  integrationsFeatureProvider,
];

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

http.Response _noServer() => throw StateError('offline: no request');

Future<void> _expectEveryFeatureUnknown(ProviderContainer c) async {
  for (final provider in _features) {
    c.listen(provider, (_, _) {});
    await expectLater(
      c.read(provider.future),
      throwsA(isA<FeatureInfoUnknown>()),
    );
  }
  expect(c.read(uploadsAdvertisedProvider), isFalse);
  expect(c.read(libraryToolsAdvertisedProvider), isFalse);
}

void main() {
  _provenanceTests();
  _unknownAndAbsentTests();
  _readFeatureTests();
}

void _provenanceTests() {
  group('provenance', () {
    test('online: each feature hands out its own block from this read, '
        'usable for network work', () async {
      SharedPreferences.setMockInitialValues({});
      final c = _container(offline: false, server: _ok);

      final history = await readTestProvider(c, historyFeatureProvider);
      final uploads = await readTestProvider(c, uploadsFeatureProvider);
      final tools = await readTestProvider(c, libraryToolsFeatureProvider);
      final integrations = await readTestProvider(
        c,
        integrationsFeatureProvider,
      );

      expect(history!.fromCache, isFalse);
      expect(history.block.version, 2);
      expect(featureForNetwork(history), same(history.block));
      expect(uploads!.fromCache, isFalse);
      expect(uploads.block.limits.maxFilesPerBatch, 100);
      expect(uploads.block.limits.receivesPerDevice, 1);
      expect(featureForNetwork(uploads), same(uploads.block));
      expect(tools!.fromCache, isFalse);
      expect(tools.block.serverDelete, isTrue);
      expect(tools.block.duplicateReview, isFalse);
      expect(featureForNetwork(tools), same(tools.block));
      expect(integrations!.fromCache, isFalse);
      expect(integrations.block.lastfm!.available, isTrue);
      expect(featureForNetwork(integrations), same(integrations.block));
      expect(c.read(uploadsAdvertisedProvider), isTrue);
      expect(c.read(libraryToolsAdvertisedProvider), isTrue);
    });

    test(
      'offline: the cached blocks are shown but never enable network work',
      () async {
        SharedPreferences.setMockInitialValues({
          'appInfo.cache': jsonEncode(_blob),
        });
        final c = _container(offline: true, server: _noServer);

        for (final provider in _features) {
          final advertised = await readTestProvider(c, provider);
          expect(advertised!.fromCache, isTrue, reason: '$advertised');
          expect(featureForNetwork<Object?>(advertised), isNull);
        }
        expect(c.read(uploadsAdvertisedProvider), isTrue);
        expect(c.read(libraryToolsAdvertisedProvider), isTrue);
      },
    );

    test('a failed refresh falls back to the cache: fromCache', () async {
      SharedPreferences.setMockInitialValues({
        'appInfo.cache': jsonEncode(_blob),
      });
      final c = _container(
        offline: false,
        server: () => http.Response('x', 500),
      );

      final uploads = await readTestProvider(c, uploadsFeatureProvider);

      expect(uploads!.fromCache, isTrue);
      expect(uploads.block.limits.maxFilesPerBatch, 100);
      final integrations = await readTestProvider(
        c,
        integrationsFeatureProvider,
      );
      expect(integrations!.block.lastfm!.available, isTrue);
      expect(featureForNetwork(integrations), isNull);
      expect((await readTestProvider(c, appInfoProvider)).fromCache, isTrue);
    });

    test('an app info handed to the scope is not a cache read', () async {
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
    });
  });
}

void _unknownAndAbsentTests() {
  group('unknown and absent', () {
    test(
      'cold offline without a cache: every feature is unknown, not absent',
      () async {
        SharedPreferences.setMockInitialValues({});
        final c = _container(offline: true, server: _noServer);

        await _expectEveryFeatureUnknown(c);
      },
    );

    test('no cache and a failed read: every feature is unknown', () async {
      SharedPreferences.setMockInitialValues({});
      final c = _container(
        offline: false,
        server: () => http.Response('x', 500),
      );

      await _expectEveryFeatureUnknown(c);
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
      'a server without a block (or with a malformed one) has no such feature',
      () async {
        SharedPreferences.setMockInitialValues({});
        final c = _container(
          offline: false,
          server: () => http.Response(
            jsonEncode({
              'entities': <dynamic, dynamic>{},
              'history': {'version': 1},
              'uploads': {'version': 1}, // no limits object
              'library_tools': {'version': 1, 'server_delete': true},
            }),
            200,
          ),
        );

        expect(await readTestProvider(c, uploadsFeatureProvider), isNull);
        expect(await readTestProvider(c, libraryToolsFeatureProvider), isNull);
        expect(await readTestProvider(c, integrationsFeatureProvider), isNull);
        expect(await readTestProvider(c, historyFeatureProvider), isNotNull);
        expect(c.read(uploadsAdvertisedProvider), isFalse);
        expect(c.read(libraryToolsAdvertisedProvider), isFalse);
        expect(featureForNetwork<Object>(null), isNull);
      },
    );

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
}

void _readFeatureTests() {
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
