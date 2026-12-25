import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

/// What the device says about its storage.
abstract interface class DeviceStorage {
  /// The size in bytes of the volume that holds [folder]. Null when the device
  /// does not say.
  Future<int?> volumeBytes(String folder);
}

/// Asks the app's runner, once for each folder: a volume keeps its size. The
/// runners of Linux and Windows do not answer.
final class ChannelDeviceStorage implements DeviceStorage {
  @visibleForTesting
  static const channel = MethodChannel('osml/device_storage');

  final _asked = <String, Future<int?>>{};

  @override
  Future<int?> volumeBytes(String folder) => _asked[folder] ??= _ask(folder);

  Future<int?> _ask(String folder) async {
    try {
      final bytes = await channel.invokeMethod<int>('volumeBytes', folder);
      return bytes == null || bytes <= 0 ? null : bytes;
    } catch (error) {
      developer.log(
        'The size of the storage could not be read; taken as unknown',
        name: 'DeviceStorage',
        error: error,
      );
      return null;
    }
  }
}

/// One for the run of the app, whose scope is built again at each sign-in.
final _deviceStorage = ChannelDeviceStorage();

final deviceStorageProvider = Provider<DeviceStorage>((ref) => _deviceStorage);

/// The size in bytes of the volume that holds the downloads. Null when it is
/// not known.
final downloadsVolumeBytesProvider = FutureProvider<int?>((ref) async {
  final storage = ref.watch(deviceStorageProvider);
  final folder = await ref.watch(downloadDirectoryProvider)();
  return storage.volumeBytes(folder.path);
});
