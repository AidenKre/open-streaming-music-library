// The settings kept on this device: rules that hold for every declared
// `Setting`, checked by walking them all, and the exact keys and defaults.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';

typedef _Expected = ({
  String key,
  Object defaultValue,
  Object other,
  Object otherStored,
});

/// Each setting's key and default, and another of its values with how that one
/// is stored.
const _expected = <Setting<Object>, _Expected>{
  Setting.downloadQuality: (
    key: 'settings.downloadQuality',
    defaultValue: 'original',
    other: '128',
    otherStored: '128',
  ),
  Setting.notifyStaleDownloads: (
    key: 'settings.notifyStaleDownloads',
    defaultValue: true,
    other: false,
    otherStored: false,
  ),
  Setting.importWithoutReview: (
    key: 'uploads.import_without_review',
    defaultValue: false,
    other: true,
    otherStored: true,
  ),
  Setting.showRediscover: (
    key: 'settings.home.showRediscover',
    defaultValue: true,
    other: false,
    otherStored: false,
  ),
  Setting.showMoreFromArtists: (
    key: 'settings.home.showMoreFromArtists',
    defaultValue: true,
    other: false,
    otherStored: false,
  ),
  Setting.theme: (
    key: 'settings.theme',
    defaultValue: AppThemeChoice.dark,
    other: AppThemeChoice.light,
    otherStored: 'light',
  ),
  Setting.rain: (
    key: 'settings.rain',
    defaultValue: true,
    other: false,
    otherStored: false,
  ),
  Setting.reduceMotion: (
    key: 'settings.reduceMotion',
    defaultValue: false,
    other: true,
    otherStored: true,
  ),
  Setting.batterySaver: (
    key: 'settings.batterySaver',
    defaultValue: false,
    other: true,
    otherStored: true,
  ),
  Setting.coverStyle: (
    key: 'settings.coverStyle',
    defaultValue: CoverStyle.asciiFullColor,
    other: CoverStyle.plain,
    otherStored: 'plain',
  ),
};

/// Every setting at its other value, as stored.
final _allOtherStored = {
  for (final e in _expected.values) e.key: e.otherStored,
};

Map<Setting<Object>, Object> _valuesOf(AppSettings settings) => {
  for (final setting in Setting.values) setting: settings.get(setting),
};

final _defaults = {
  for (final MapEntry(:key, :value) in _expected.entries)
    key: value.defaultValue,
};

final _allOther = {
  for (final MapEntry(:key, :value) in _expected.entries) key: value.other,
};

/// The stored preferences, whose bool and String writes go through [onWrite]
/// first; one that answers false is refused.
class _GuardedPrefs implements SharedPreferences {
  _GuardedPrefs(this._stored, this.onWrite);

  final SharedPreferences _stored;
  Future<bool> Function(String key) onWrite;

  @override
  Object? get(String key) => _stored.get(key);
  @override
  String? getString(String key) => _stored.getString(key);
  @override
  Future<bool> setBool(String key, bool value) async =>
      await onWrite(key) && await _stored.setBool(key, value);
  @override
  Future<bool> setString(String key, String value) async =>
      await onWrite(key) && await _stored.setString(key, value);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A session scope over [prefs]; signed in, with [serverQuality] as the
/// server's stream quality, when that is given.
ProviderContainer _scope(SharedPreferences prefs, {String? serverQuality}) =>
    testContainer(
      api: testApiClient(
        serverQuality == null ? '' : 'http://localhost:8000',
        MockClient(
          (_) async => serverQuality == null
              ? fail('unexpected request')
              : http.Response('{"quality":"$serverQuality"}', 200),
        ),
      ),
      gate: FixedGate(
        const BindingVerified(token: 'bind', instanceId: 'inst-1'),
      ),
      overrides: [
        sharedPreferencesProvider.overrideWith((_) async => prefs),
        if (serverQuality != null) ...signedInOverrides,
      ],
    );

/// What a new app session on [prefs] loads.
Future<AppSettings> _load(SharedPreferences prefs) =>
    _scope(prefs).read(settingsProvider.future);

Future<(ProviderContainer, SettingsNotifier)> _loaded(
  SharedPreferences prefs, {
  String? serverQuality,
}) async {
  final container = _scope(prefs, serverQuality: serverQuality);
  await container.read(settingsProvider.future);
  return (container, container.read(settingsProvider.notifier));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  _declarationTests();
  _loadTests();
  _setTests();
  _failedWriteTests();
  _writeOrderTests();
  _streamQualityTests();
  _equalityTests();
}

void _declarationTests() {
  test('every setting has its key and default', () {
    expect(
      {for (final s in Setting.values) s: (s.key, s.defaultValue)},
      {
        for (final MapEntry(:key, :value) in _expected.entries)
          key: (value.key, value.defaultValue),
      },
    );
  });

  test('no two settings share a key', () {
    final keys = [for (final s in Setting.values) s.key];
    expect(keys.toSet(), hasLength(keys.length));
    expect(keys, isNot(contains('settings.streamQuality')));
  });
}

void _loadTests() {
  test('with nothing stored every setting has its default', () async {
    final prefs = await SharedPreferences.getInstance();

    expect(_valuesOf(await _load(prefs)), _defaults);
  });

  test('a setting whose key is absent has its default, the others their '
      'stored value', () async {
    for (final setting in Setting.values) {
      SharedPreferences.setMockInitialValues(
        {..._allOtherStored}..remove(setting.key),
      );
      final prefs = await SharedPreferences.getInstance();

      expect(_valuesOf(await _load(prefs)), {
        ..._allOther,
        setting: setting.defaultValue,
      }, reason: setting.name);
    }
  });

  test('a stored value that is not one of the setting reads as its default, '
      'the others as stored', () async {
    for (final setting in Setting.values) {
      for (final invalid in <Object>[
        'no such value',
        7,
        <String>['light'],
      ]) {
        SharedPreferences.setMockInitialValues({
          ..._allOtherStored,
          setting.key: invalid,
        });
        final prefs = await SharedPreferences.getInstance();

        expect(_valuesOf(await _load(prefs)), {
          ..._allOther,
          setting: setting.defaultValue,
        }, reason: '${setting.name}: $invalid');
      }
    }
  });
}

void _setTests() {
  test('a set value is stored under its key, shown and read back; the other '
      'settings stay', () async {
    for (final MapEntry(key: setting, value: expected) in _expected.entries) {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final (container, notifier) = await _loaded(prefs);

      await notifier.set(setting, expected.other);

      expect(prefs.getKeys(), {expected.key});
      expect(prefs.get(expected.key), expected.otherStored);
      final values = {..._defaults, setting: expected.other};
      expect(_valuesOf(container.read(settingsProvider).value!), values);
      expect(_valuesOf(await _load(prefs)), values);
    }
  });

  test('every setting can be set back to its default', () async {
    SharedPreferences.setMockInitialValues(_allOtherStored);
    final prefs = await SharedPreferences.getInstance();
    final (container, notifier) = await _loaded(prefs);
    expect(_valuesOf(container.read(settingsProvider).value!), _allOther);

    for (final setting in Setting.values) {
      await notifier.set(setting, setting.defaultValue);
    }

    expect(_valuesOf(container.read(settingsProvider).value!), _defaults);
    expect(_valuesOf(await _load(prefs)), _defaults);
  });

  test('every theme and cover style is stored by name and read back', () async {
    final prefs = await SharedPreferences.getInstance();
    final (_, notifier) = await _loaded(prefs);

    for (final theme in AppThemeChoice.values) {
      await notifier.set(Setting.theme, theme);
      expect(prefs.getString('settings.theme'), theme.name);
      expect((await _load(prefs)).get(Setting.theme), theme);
    }
    for (final style in CoverStyle.values) {
      await notifier.set(Setting.coverStyle, style);
      expect(prefs.getString('settings.coverStyle'), style.name);
      expect((await _load(prefs)).get(Setting.coverStyle), style);
    }
  });

  test('a setting set before the settings have loaded leaves the others as '
      'stored', () async {
    SharedPreferences.setMockInitialValues(_allOtherStored);
    final container = _scope(await SharedPreferences.getInstance());

    await container.read(settingsProvider.notifier).set(Setting.rain, true);

    expect(_valuesOf(container.read(settingsProvider).value!), {
      ..._allOther,
      Setting.rain: true,
    });
  });
}

void _failedWriteTests() {
  test('a write the device refuses throws, and the old value stays', () async {
    SharedPreferences.setMockInitialValues(_allOtherStored);
    final stored = await SharedPreferences.getInstance();
    final attempts = <String>[];
    final prefs = _GuardedPrefs(stored, (key) async {
      attempts.add(key);
      return false;
    });
    final (container, notifier) = await _loaded(prefs);

    for (final setting in Setting.values) {
      await expectLater(
        notifier.set(setting, setting.defaultValue),
        throwsStateError,
        reason: setting.name,
      );
    }

    expect(attempts, [for (final s in Setting.values) s.key]);
    expect(_valuesOf(container.read(settingsProvider).value!), _allOther);

    prefs.onWrite = (_) async => true;
    await notifier.set(Setting.rain, true);
    expect(
      container.read(settingsProvider).value!.get(Setting.rain),
      isTrue,
      reason: 'a failed write does not hold up the next one',
    );
  });

  test('a value that is not one of the setting is refused and not '
      'stored', () async {
    final prefs = await SharedPreferences.getInstance();
    final (container, notifier) = await _loaded(prefs);

    await expectLater(
      notifier.set(Setting.downloadQuality, 'hi-res'),
      throwsArgumentError,
    );
    await expectLater(
      notifier.set<Object>(Setting.rain, 'yes'),
      throwsA(isA<TypeError>()),
    );

    expect(prefs.getKeys(), isEmpty);
    expect(_valuesOf(container.read(settingsProvider).value!), _defaults);
  });
}

void _writeOrderTests() {
  test('writes run one after another and all land', () async {
    final writes = <(String, Completer<bool>)>[];
    final prefs = _GuardedPrefs(await SharedPreferences.getInstance(), (key) {
      final done = Completer<bool>();
      writes.add((key, done));
      return done.future;
    });
    final (container, notifier) = await _loaded(prefs);

    final all = Future.wait([
      notifier.set(Setting.showRediscover, false),
      notifier.set(Setting.theme, AppThemeChoice.light),
      notifier.set(Setting.theme, AppThemeChoice.dark),
    ]);
    for (final (index, key) in [
      'settings.home.showRediscover',
      'settings.theme',
      'settings.theme',
    ].indexed) {
      await pumpEventQueue();
      expect(writes, hasLength(index + 1), reason: 'one write at a time');
      expect(writes.last.$1, key);
      writes.last.$2.complete(true);
    }
    await all;

    expect(_valuesOf(container.read(settingsProvider).value!), {
      ..._defaults,
      Setting.showRediscover: false,
    });
    expect(prefs.getString('settings.theme'), 'dark');
  });
}

void _streamQualityTests() {
  test('a session stream quality and the settings keep each other', () async {
    SharedPreferences.setMockInitialValues(_allOtherStored);
    final prefs = await SharedPreferences.getInstance();
    final (container, notifier) = await _loaded(prefs);

    notifier.setStreamQualityTemporary('320');
    expect(_valuesOf(container.read(settingsProvider).value!), _allOther);

    await notifier.set(Setting.rain, true);
    final settings = container.read(settingsProvider).value!;
    expect(settings.streamQuality, '320');
    expect(settings.persistedStreamQuality, 'original');
    expect(settings.streamQualityChangeKind, QualityChangeKind.temporary);
  });

  test('the backend reconcile keeps the settings', () async {
    SharedPreferences.setMockInitialValues(_allOtherStored);
    final prefs = await SharedPreferences.getInstance();
    final (container, notifier) = await _loaded(prefs, serverQuality: '256');
    await notifier.debugBackendSyncDone;

    final settings = container.read(settingsProvider).value!;
    expect(settings.streamQuality, '256');
    expect(_valuesOf(settings), _allOther);
  });
}

void _equalityTests() {
  test('settings are equal when every value is', () async {
    final loaded = await _load(await SharedPreferences.getInstance());
    expect(loaded, const AppSettings());
    expect(loaded.hashCode, const AppSettings().hashCode);

    for (final MapEntry(key: setting, value: expected) in _expected.entries) {
      final changed = loaded.withValue(setting, expected.other);
      expect(changed, isNot(loaded), reason: setting.name);
      final back = changed.withValue(setting, setting.defaultValue);
      expect(back, loaded, reason: setting.name);
      expect(back.hashCode, loaded.hashCode, reason: setting.name);
    }
  });

  test('settings that differ in a part of the stream quality are not '
      'equal', () {
    const settings = AppSettings();
    for (final changed in [
      settings.withStreamQuality(persisted: '128'),
      settings.withStreamQuality(persisted: 'original', temporary: '128'),
      settings.withStreamQuality(
        persisted: 'original',
        changeKind: QualityChangeKind.full,
      ),
    ]) {
      expect(changed, isNot(settings));
    }
  });
}
