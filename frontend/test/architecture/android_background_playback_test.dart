// What Android needs to play with the screen off, and to start the app from a
// headset button without its screen. Neither the manifest nor the Kotlin files
// are compiled into a Dart test, so a gap there would only show on a device.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/codec_support.dart';

import '../helpers/android_manifest.dart';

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
    final sources = readKotlinSources().values.where(declaration.hasMatch);
    expect(sources, hasLength(1), reason: 'the manifest names $name');
    final source = sources.single;
    expect(source, contains('"${CodecSupport.channel.name}"'));
    expect(source, contains('"decodableAudioCodecs"'));
    // The answer has to be in place for each engine, also one that is made
    // after the first was destroyed.
    expect(source, contains('FlutterInjector.setInstance('));
  });
}
