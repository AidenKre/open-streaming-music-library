// The Android side of the app's channels is plain text to Dart, so a renamed
// channel, method or codec key there would only show on a device as "codecs
// unknown" or as a storage without a size. This reads the Kotlin files and
// holds them to what CodecSupport.probe and ChannelDeviceStorage send and
// understand.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/services/device_storage.dart';

import '../helpers/android_sources.dart';
import '../helpers/devices.dart';

const _channels = [CodecSupport.channel, ChannelDeviceStorage.channel];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final kotlin = readKotlinSources().join('\n');

  test('the Kotlin channels are those Dart asks', () {
    final names = RegExp(
      r'MethodChannel\([^,]+,\s*"([^"]+)"',
    ).allMatches(kotlin).map((m) => m.group(1)).toList();
    expect(
      names,
      unorderedEquals([for (final channel in _channels) channel.name]),
    );
  });

  test('the Kotlin handlers answer the methods Dart calls', () async {
    final asked = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in _channels) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        asked[channel.name] = call.method;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
    await CodecSupport.probe(androidDevice);
    await ChannelDeviceStorage().volumeBytes('/downloads');
    final handled = {
      for (final m in RegExp(
        r'MethodChannel\([^,]+,\s*"([^"]+)".*?call\.method == "([^"]+)"',
        dotAll: true,
      ).allMatches(kotlin))
        m.group(1)!: m.group(2)!,
    };
    expect(asked, hasLength(_channels.length));
    expect(handled, asked);
  });

  test(
    'every codec key the Kotlin side can answer is an AudioCodecFamily name',
    () {
      final keys = [
        ...RegExp(r'mutableListOf\(([^)]*)\)')
            .allMatches(kotlin)
            .expand((m) => RegExp(r'"([^"]+)"').allMatches(m.group(1)!))
            .map((m) => m.group(1)!),
        ...RegExp(
          r'"([^"]+)" to "audio/',
        ).allMatches(kotlin).map((m) => m.group(1)!),
      ];
      expect(keys, isNotEmpty);
      final families = {for (final f in AudioCodecFamily.values) f.name};
      expect(
        [
          for (final k in keys)
            if (!families.contains(k)) k,
        ],
        isEmpty,
        reason: 'keys: $keys',
      );
      for (final k in keys) {
        expect(AudioCodecFamily.of(k)?.name, k, reason: k);
      }
    },
  );
}
