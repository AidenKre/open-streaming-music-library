import 'package:frontend/services/device_storage.dart';

/// Knows the volumes of [volumes], by folder. Any other has no known size.
class FakeDeviceStorage implements DeviceStorage {
  const FakeDeviceStorage(this.volumes);

  final Map<String, int> volumes;

  @override
  Future<int?> volumeBytes(String folder) async => volumes[folder];
}
