// The icon files of each platform. The App Store refuses a transparent icon,
// and the icon Dart names by a text is looked up only when the app runs.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/main.dart';

import '../helpers/android_sources.dart';
import '../helpers/png_size.dart';

const _sets = [
  'ios/Runner/Assets.xcassets/AppIcon.appiconset',
  'macos/Runner/Assets.xcassets/AppIcon.appiconset',
];

const _res = 'android/app/src/main/res';

/// Pixels per dp of each density Android picks a picture by.
const _densities = {
  'mdpi': 1.0,
  'hdpi': 1.5,
  'xhdpi': 2.0,
  'xxhdpi': 3.0,
  'xxxhdpi': 4.0,
};

List<String> _chunkTypes(ByteData data) {
  final types = <String>[];
  for (var at = 8; at < data.lengthInBytes; at += data.getUint32(at) + 12) {
    types.add(String.fromCharCodes(data.buffer.asUint8List(at + 4, 4)));
  }
  return types;
}

void _expectOpaquePng(File file, (int, int) size) {
  final bytes = file.readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  final name = file.path;

  expect(_chunkTypes(data).first, 'IHDR', reason: name);
  expect(pngSize(bytes), size, reason: name);
  // Colour types 4 and 6 carry alpha; tRNS adds it to the others.
  expect(data.getUint8(25), isNot(anyOf(4, 6)), reason: name);
  expect(_chunkTypes(data), isNot(contains('tRNS')), reason: name);
}

/// The launcher icon the manifest names, as `type/name`.
String _launcherIcon() => androidAttribute(
  applicationTag(readAndroidManifest())!,
  'icon',
)!.substring(1);

void main() {
  _appleIcons();
  _androidLauncherIcon();
  _androidNotificationIcon();
}

void _appleIcons() {
  for (final set in _sets) {
    test('$set has every icon at its size and opaque', () {
      final contents =
          jsonDecode(File('$set/Contents.json').readAsStringSync())
              as Map<String, dynamic>;
      final images = (contents['images'] as List).cast<Map<String, dynamic>>();
      expect(images, isNotEmpty);

      for (final image in images) {
        final name = image['filename'] as String;
        final scale = int.parse((image['scale'] as String).split('x').first);
        final [width, height] = (image['size'] as String)
            .split('x')
            .map((side) => (double.parse(side) * scale).round())
            .toList();
        _expectOpaquePng(File('$set/$name'), (width, height));
      }
    });
  }
}

void _androidLauncherIcon() {
  group('the Android launcher icon', () {
    test('is opaque and 48 dp at every density', () {
      final [type, name] = _launcherIcon().split('/');

      for (final MapEntry(key: density, value: factor) in _densities.entries) {
        final side = (48 * factor).round();
        _expectOpaquePng(File('$_res/$type-$density/$name.png'), (side, side));
      }
    });

    test('is adaptive, each layer 108 dp at every density or a colour', () {
      final [type, name] = _launcherIcon().split('/');
      final adaptive = File(
        '$_res/$type-anydpi-v26/$name.xml',
      ).readAsStringSync();
      final layers = {
        for (final layer in RegExp(
          r'<(background|foreground)\s+android:drawable="@(\w+)/(\w+)"',
        ).allMatches(adaptive))
          layer[1]!: (type: layer[2]!, name: layer[3]!),
      };
      expect(layers.keys, unorderedEquals(['background', 'foreground']));

      for (final layer in layers.values) {
        if (layer.type == 'color') {
          final values = Directory('$_res/values')
              .listSync()
              .whereType<File>()
              .map((file) => file.readAsStringSync())
              .join();
          expect(values, contains('<color name="${layer.name}">'));
          continue;
        }
        for (final MapEntry(key: density, value: factor)
            in _densities.entries) {
          final file = File('$_res/${layer.type}-$density/${layer.name}.png');
          final side = (108 * factor).round();
          expect(pngSize(file.readAsBytesSync()), (
            side,
            side,
          ), reason: file.path);
        }
      }
    });
  });
}

void _androidNotificationIcon() {
  group('the notification of the playing music', () {
    test('names a flat white drawable that a release build keeps', () async {
      final messenger =
          TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      Map<Object?, Object?>? config;
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.ryanheise.audio_service.client.methods'),
        (call) async {
          final arguments = call.arguments as Map<Object?, Object?>;
          config = arguments['config'] as Map<Object?, Object?>;
          return null;
        },
      );
      // The plugin's cache asks for a folder, which no test has: unanswered,
      // it cannot fail after the test.
      messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) => Completer<Object?>().future,
      );
      await startMediaSession();
      final icon = config!['androidNotificationIcon']! as String;
      final drawable = File('$_res/$icon.xml');
      expect(drawable.existsSync(), isTrue, reason: drawable.path);
      final colours = RegExp(
        r'android:(?:fill|stroke)Color="([^"]+)"',
      ).allMatches(drawable.readAsStringSync()).map((match) => match[1]);
      expect(colours, isNotEmpty);
      expect(colours, everyElement('#FFFFFFFF'));

      // The name reaches Android only as a text from Dart, so the resource
      // shrinker sees no use of it.
      final kept = RegExp(
        r'tools:keep="([^"]+)"',
      ).firstMatch(File('$_res/raw/keep.xml').readAsStringSync())![1]!;
      expect(kept.split(','), contains('@$icon'));
    });
  });
}
