// The runners of the iPhone and the Mac are plain text to Dart, so a renamed
// channel or method there would only show on a device: as a storage without a
// size, motion that is not reduced or a file that is not shown.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/file_location.dart';

import '../helpers/apple_sources.dart';
import '../helpers/devices.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a channel of a runner is read with the methods it answers', () {
    expect(
      swiftChannels('''
let a = FlutterMethodChannel(name: "till/coins", binaryMessenger: b)
a.setMethodCallHandler { call, result in
  // guard call.method == "old" else { return }
  guard call.method == "count", let c = call.arguments as? String else {}
}
let d = FlutterMethodChannel(
  name: "till/tray",
  binaryMessenger: b
)
d.setMethodCallHandler { call, result in
  switch call.method {
  case "open", "shut": result("done")
  case "lock":
    result(nil)
  default: result(FlutterMethodNotImplemented)
  }
}
let e = FlutterMethodChannel(name: "till/bell", binaryMessenger: b)
'''),
      {
        'till/coins': {'count'},
        'till/tray': {'open', 'shut', 'lock'},
        'till/bell': <String>{},
      },
    );
  });

  test('the runners of the iPhone and the Mac answer what Dart asks', () async {
    final storage = await _askedOf(
      ChannelDeviceStorage.channel,
      () => ChannelDeviceStorage().volumeBytes('/downloads'),
    );
    final motion = await _askedOf(SystemReduceMotion.channel, () async {
      final scope = ProviderContainer.test(
        overrides: [capabilitiesProvider.overrideWithValue(macDevice)],
      );
      scope.read(systemReduceMotionProvider);
      return null;
    });
    final files = await _askedOf(
      NativeFileLocation.channel,
      () => NativeFileLocation(capabilities: macDevice).show('/music/a.flac'),
    );

    expect(storage.values.single, hasLength(1));
    expect(motion.values.single, hasLength(1));
    expect(files.values.single, hasLength(2));
    expect(swiftChannels(readRunnerSwift('ios')), storage);
    expect(swiftChannels(readRunnerSwift('macos')), {
      ...storage,
      ...motion,
      ...files,
    });
  });
}

/// The methods that [ask] calls on [channel], which says no to each, by the
/// name of the channel.
Future<Map<String, Set<String>>> _askedOf(
  MethodChannel channel,
  Future<Object?> Function() ask,
) async {
  final asked = <String>{};
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    asked.add(call.method);
    return channel == NativeFileLocation.channel ? false : null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  await ask();
  return {channel.name: asked};
}
