// The default stream quality is the server's. Changes of it are sent one at a
// time, so the last choice is the one kept, and a quality chosen for this
// session while one is on its way outlives the answer.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/test_container.dart';

class _Resets extends LocalResetService {
  _Resets(super.ref);
  int started = 0;
  @override
  int get generation => started;
}

/// The settings of a device, and a server that answers a new default only when
/// the test says so.
class _Settings {
  _Settings._(this.prefs);

  static Future<_Settings> create() async {
    SharedPreferences.setMockInitialValues({'settings.streamQuality': '256'});
    final settings = _Settings._(await SharedPreferences.getInstance());
    await settings.container.read(settingsProvider.future);
    return settings;
  }

  final SharedPreferences prefs;

  /// The qualities the server got, oldest first.
  final sent = <String>[];
  final _held = <Completer<http.Response>>[];
  late final _Resets _resets;

  late final ProviderContainer container = testContainer(
    api: testApiClient(
      'http://s',
      MockClient((request) {
        sent.add((jsonDecode(request.body) as Map)['quality'] as String);
        final answer = Completer<http.Response>();
        _held.add(answer);
        return answer.future;
      }),
    ),
    overrides: [
      sharedPreferencesProvider.overrideWith((_) async => prefs),
      localResetServiceProvider.overrideWith((ref) => _resets = _Resets(ref)),
    ],
  );

  SettingsNotifier get notifier => container.read(settingsProvider.notifier);

  AppSettings get now => container.read(settingsProvider).value!;

  void answer({int status = 200}) =>
      _held.removeAt(0).complete(http.Response('{}', status));

  void startReset() {
    container.read(localResetServiceProvider);
    _resets.started++;
  }
}

void main() {
  _orderTests();
  _sessionTests();
}

void _orderTests() {
  test('a second default is sent once the first is answered, and is the one '
      'kept', () async {
    final settings = await _Settings.create();
    final first = settings.notifier.setStreamQualityFull('128');
    final second = settings.notifier.setStreamQualityFull('320');
    await pumpEventQueue();
    expect(settings.sent, ['128']);

    settings.answer();
    await first;
    await pumpEventQueue();
    expect(settings.sent, ['128', '320']);
    settings.answer();
    await second;

    expect(settings.now.streamQuality, '320');
    expect(settings.prefs.getString('settings.streamQuality'), '320');
  });

  test('a first default that the server refuses fails alone, and the second '
      'is sent after it', () async {
    final settings = await _Settings.create();
    final first = settings.notifier.setStreamQualityFull('128');
    final second = settings.notifier.setStreamQualityFull('320');
    final refused = expectLater(first, throwsA(isA<ApiException>()));
    await pumpEventQueue();
    expect(settings.sent, ['128']);

    settings.answer(status: 400);
    await refused;
    expect(settings.now.streamQuality, '256');
    await pumpEventQueue();
    settings.answer();
    await second;

    expect(settings.sent, ['128', '320']);
    expect(settings.now.streamQuality, '320');
  });

  test('a default that still waits when a reset starts is never '
      'sent', () async {
    final settings = await _Settings.create();
    final first = settings.notifier.setStreamQualityFull('128');
    final second = settings.notifier.setStreamQualityFull('320');
    await pumpEventQueue();
    settings.startReset();
    settings.answer();
    await first;
    // Were it sent, it would wait for an answer here.
    await second;

    expect(settings.sent, ['128']);
    expect(settings.now.streamQuality, '256');
  });
}

void _sessionTests() {
  test('a quality chosen for this session while a default is saved stays, '
      'and the next default clears it', () async {
    final settings = await _Settings.create();
    settings.notifier.setStreamQualityTemporary('192');
    final first = settings.notifier.setStreamQualityFull('128');
    await pumpEventQueue();
    // The same one again is a new choice too.
    settings.notifier.setStreamQualityTemporary('192');
    settings.answer();
    await first;
    expect(settings.now.streamQuality, '192');
    expect(settings.now.persistedStreamQuality, '128');
    expect(
      settings.now.streamQualityChangeKind,
      QualityChangeKind.temporary,
      reason: 'the quality in use did not change',
    );

    final second = settings.notifier.setStreamQualityFull('320');
    await pumpEventQueue();
    settings.answer();
    await second;
    expect(settings.now.temporaryStreamQuality, isNull);
    expect(settings.now.streamQuality, '320');
    expect(settings.now.streamQualityChangeKind, QualityChangeKind.full);
  });

  test('a quality chosen for this session after a default that still waits '
      'its turn stays', () async {
    final settings = await _Settings.create();
    final first = settings.notifier.setStreamQualityFull('128');
    final second = settings.notifier.setStreamQualityFull('320');
    settings.notifier.setStreamQualityTemporary('192');
    await pumpEventQueue();
    settings.answer();
    await first;
    await pumpEventQueue();
    settings.answer();
    await second;

    expect(settings.now.streamQuality, '192');
    expect(settings.now.persistedStreamQuality, '320');
  });
}
