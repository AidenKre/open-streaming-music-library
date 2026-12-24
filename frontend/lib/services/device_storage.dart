import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:riverpod/riverpod.dart';

/// What the device says about its storage.
abstract interface class DeviceStorage {
  /// The size in bytes of the volume that holds [folder]. Null when the device
  /// does not say.
  Future<int?> volumeBytes(String folder);
}

/// Asks the app's runner, once for each folder.
final class ChannelDeviceStorage implements DeviceStorage {
  @visibleForTesting
  static const channel = MethodChannel('osml/device_storage');

  @override
  Future<int?> volumeBytes(String folder) => throw UnimplementedError();
}

final deviceStorageProvider = Provider<DeviceStorage>(
  (ref) => throw UnimplementedError(),
);

/// The size in bytes of the volume that holds the downloads. Null when it is
/// not known.
final downloadsVolumeBytesProvider = FutureProvider<int?>(
  (ref) => throw UnimplementedError(),
);
