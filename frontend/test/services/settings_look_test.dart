import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';

ApiClient api = testApiClient(
  '',
  MockClient((_) async => fail('unexpected request')),
);

/// The connection of a session scope, verified for good (the backend
/// reconcile is a gated network runner).
const _verified = BindingVerified(token: 'bind', instanceId: 'inst-1');

/// A session scope over [prefs] and the current [api], with a verified
/// connection and no database.
ProviderContainer _containerWith(SharedPreferences prefs) => testContainer(
  api: api,
  gate: FixedGate(_verified),
  overrides: [
    sharedPreferencesProvider.overrideWith((_) async => prefs),
    // Signed in only when a server is configured ("no server" = signed
    // out).
    if (api.baseUrl.isNotEmpty) ...signedInOverrides,
  ],
);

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

  group('look and effects settings', () {
    _loadTests();
    _setterTests();
    _keptTests();
    _equalityTests();
  });
}

void _loadTests() {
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
}

void _setterTests() {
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
}

void _keptTests() {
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
}

void _equalityTests() {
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
}
