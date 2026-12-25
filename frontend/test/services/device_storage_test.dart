import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/fake_device_storage.dart';
import '../helpers/test_container.dart';

/// The runner's end of the channel. [asked] holds the folders it was asked
/// for.
class _Runner {
  _Runner(Object? Function(String folder) answer) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(ChannelDeviceStorage.channel, (
      call,
    ) async {
      final folder = call.arguments as String;
      asked.add(folder);
      return answer(folder);
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        ChannelDeviceStorage.channel,
        null,
      ),
    );
  }

  final asked = <String>[];
}

/// A signed-in scope whose downloads are in [folder].
ProviderContainer _scope(String folder, {DeviceStorage? storage}) =>
    testContainer(
      overrides: [
        downloadDirectoryProvider.overrideWithValue(
          () async => Directory(folder),
        ),
        if (storage != null) deviceStorageProvider.overrideWithValue(storage),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _answerTests();
  _noAnswerTests();
  _providerTests();
}

void _answerTests() {
  test('the device is asked once for each folder, also while its answer is '
      'out', () async {
    final runner = _Runner((folder) => folder == '/music' ? 32000 : 64000);
    final storage = ChannelDeviceStorage();

    expect(
      await Future.wait([
        storage.volumeBytes('/music'),
        storage.volumeBytes('/music'),
        storage.volumeBytes('/card'),
      ]),
      [32000, 32000, 64000],
    );
    expect(await storage.volumeBytes('/music'), 32000);
    expect(runner.asked, ['/music', '/card']);
  });
}

void _noAnswerTests() {
  for (final (name, answer) in <(String, Object? Function(String))>[
    ('has no handler', (_) => throw MissingPluginException()),
    ('fails', (_) => throw PlatformException(code: 'gone')),
    ('answers nothing', (_) => null),
    ('answers 0', (_) => 0),
    ('answers less than 0', (_) => -1),
    ('answers no number', (_) => '32 GB'),
  ]) {
    test('a device that $name has no known size, and is not asked '
        'again', () async {
      final runner = _Runner(answer);
      final storage = ChannelDeviceStorage();

      expect(await storage.volumeBytes('/music'), isNull);
      expect(await storage.volumeBytes('/music'), isNull);
      expect(runner.asked, ['/music']);
    });
  }
}

void _providerTests() {
  test('the size is that of the volume with the downloads', () async {
    const storage = FakeDeviceStorage({'/covers': 1, '/downloads': 32000});

    expect(
      await readTestProvider(
        _scope('/downloads', storage: storage),
        downloadsVolumeBytesProvider,
      ),
      32000,
    );
    expect(
      await readTestProvider(
        _scope('/unknown', storage: storage),
        downloadsVolumeBytesProvider,
      ),
      isNull,
    );
  });

  test('the scope of a new sign-in does not ask the device again', () async {
    final runner = _Runner((_) => 32000);

    for (final scope in [_scope('/one-run'), _scope('/one-run')]) {
      expect(
        await readTestProvider(scope, downloadsVolumeBytesProvider),
        32000,
      );
    }
    expect(runner.asked, ['/one-run']);
  });
}
