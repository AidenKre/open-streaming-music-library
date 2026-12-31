// What Android needs to play with the screen off, and to start the app from a
// headset button without its screen. Neither the manifest nor the Kotlin files
// are compiled into a Dart test, so a gap there would only show on a device.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/codec_support.dart';

import '../helpers/android_sources.dart';

void main() {
  _permissions();
  _startWithoutScreen();
}

void _permissions() {
  test('the manifest asks for what background playback needs', () {
    final asked = [
      for (final tag in RegExp(
        r'<uses-permission\b[^>]*>',
      ).allMatches(readAndroidManifest()))
        androidAttribute(tag.group(0)!, 'name'),
    ];
    expect(
      asked,
      containsAll([
        'android.permission.WAKE_LOCK',
        'android.permission.FOREGROUND_SERVICE',
        'android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK',
      ]),
    );
  });
}

void _startWithoutScreen() {
  test('the application class answers which codecs the device decodes', () {
    final name = androidAttribute(
      applicationTag(readAndroidManifest())!,
      'name',
    )!;
    final className = name.split('.').last;
    final declaration = RegExp(
      'class ${RegExp.escape(className)}\\s*:\\s*Application\\(\\)',
    );
    final sources = readKotlinSources().where(declaration.hasMatch);
    expect(sources, hasLength(1), reason: 'the manifest names $name');
    final source = sources.single;

    // Flutter takes the FlutterJNI of each engine from the installed factory,
    // also for an engine that is made after the first was destroyed.
    final factory = _nameIn(
      _declarationOf(className, source),
      r'FlutterInjector\.setInstance\(\s*FlutterInjector\.Builder\(\)'
      r'\s*\.setFlutterJNIFactory\((\w+)\(\)\)',
    );
    final jni = _nameIn(
      _declarationOf(factory, source),
      r'fun provideFlutterJNI\(\): FlutterJNI = (\w+)\(\)',
    );
    final answer = _nameIn(
      _declarationOf(jni, source),
      r'super\.setPlatformMessageHandler\(handler\)\s*'
      r'if \(handler is BinaryMessenger\) (\w+)\(handler\)',
    );
    expect(
      _declarationOf(answer, source),
      allOf(
        contains('"${CodecSupport.channel.name}"'),
        contains('"decodableAudioCodecs"'),
      ),
    );
  });
}

/// The top-level Kotlin class or function [name] in [source], to its closing
/// brace.
String _declarationOf(String name, String source) {
  final found = RegExp(
    '^[a-z ]*(?:class|fun) $name\\b.*?^}',
    multiLine: true,
    dotAll: true,
  ).firstMatch(source);
  expect(found, isNotNull, reason: 'no declaration of $name');
  return found!.group(0)!;
}

/// The name that [pattern] captures in [declaration].
String _nameIn(String declaration, String pattern) {
  final found = RegExp(pattern).firstMatch(declaration);
  expect(found, isNotNull, reason: '$pattern is not in:\n$declaration');
  return found!.group(1)!;
}
