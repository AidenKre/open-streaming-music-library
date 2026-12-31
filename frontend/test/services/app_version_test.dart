import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_version.dart';
import 'package:riverpod/riverpod.dart';

/// The methods asked of the native side.
final _asked = <String>[];

const _native = [TargetPlatform.iOS, TargetPlatform.macOS];

void _answer(Future<Object?> Function() reply) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(appVersionChannel, (call) {
          _asked.add(call.method);
          return reply();
        });

void _noNativeSide() => TestDefaultBinaryMessengerBinding
    .instance
    .defaultBinaryMessenger
    .setMockMethodCallHandler(appVersionChannel, null);

Future<(String?, String?)> _read([ProviderContainer? container]) async {
  final scope = container ?? ProviderContainer.test();
  final value = await scope.read(appVersionProvider.future);
  return (value.version, value.buildNumber);
}

void _valueTests() {
  for (final platform in _native) {
    test('a container with nothing but the fake source gives both on '
        '${platform.name}', () async {
      debugDefaultTargetPlatformOverride = platform;
      _answer(() async => {'version': '7.3.1', 'build': '4242'});
      expect(await _read(), ('7.3.1', '4242'));
      expect(_asked, ['read']);
    });
  }

  test('the values arrive as the bundle has them', () async {
    _answer(() async => {'version': ' 1.0.0-beta ', 'build': '0042'});
    expect(await _read(), (' 1.0.0-beta ', '0042'));
  });

  test('the native side is asked once', () async {
    _answer(() async => {'version': '7.3.1', 'build': '4242'});
    final container = ProviderContainer.test();
    await _read(container);
    expect(await _read(container), ('7.3.1', '4242'));
    expect(_asked, hasLength(1));
  });
}

void _unknownTests() {
  final answers = <String, (Object?, (String?, String?))>{
    'a missing version': ({'build': '4242'}, (null, '4242')),
    'a missing build number': ({'version': '7.3.1'}, ('7.3.1', null)),
    'null values': ({'version': null, 'build': null}, (null, null)),
    'empty and blank values': ({'version': '', 'build': '  '}, (null, null)),
    'values that are not text': (
      {
        'version': 7,
        'build': ['4242'],
      },
      (null, null),
    ),
    'other keys': ({'name': '7.3.1'}, (null, null)),
    'a null answer': (null, (null, null)),
    'a number': (4242, (null, null)),
    'a list': (['7.3.1', '4242'], (null, null)),
  };
  for (final MapEntry(:key, value: (answer, expected)) in answers.entries) {
    test('$key gives unknown and is not asked again', () async {
      _answer(() async => answer);
      final container = ProviderContainer.test();
      expect(await _read(container), expected);
      expect(await _read(container), expected);
      expect(_asked, hasLength(1));
    });
  }

  test('a failed call gives unknown and is not asked again', () async {
    _answer(() async => throw PlatformException(code: 'no'));
    final container = ProviderContainer.test();
    expect(await _read(container), (null, null));
    expect(await _read(container), (null, null));
    expect(_asked, hasLength(1));
  });

  test('no native side gives unknown', () async {
    _noNativeSide();
    await expectLater(
      appVersionChannel.invokeMethod<Object?>('read'),
      throwsA(isA<MissingPluginException>()),
    );
    expect(await _read(), (null, null));
  });
}

void _otherPlatformTests() {
  test('nothing is asked and both are unknown', () async {
    _answer(() async => {'version': '7.3.1', 'build': '4242'});
    for (final platform in TargetPlatform.values) {
      if (_native.contains(platform)) continue;
      debugDefaultTargetPlatformOverride = platform;
      expect(await _read(), (null, null), reason: platform.name);
    }
    expect(_asked, isEmpty);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    _asked.clear();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    _noNativeSide();
  });

  group('the two values', _valueTests);
  group('an unknown value', _unknownTests);
  group('other platforms', _otherPlatformTests);
}
