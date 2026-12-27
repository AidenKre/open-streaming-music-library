import 'package:flutter/foundation.dart';
import 'package:frontend/services/capabilities.dart';

/// Devices for tests, whatever machine they run on.
const macDevice = Capabilities(platform: TargetPlatform.macOS);
const windowsDevice = Capabilities(platform: TargetPlatform.windows);
const linuxDevice = Capabilities(platform: TargetPlatform.linux);
const iPhoneDevice = Capabilities(platform: TargetPlatform.iOS);
const androidDevice = Capabilities(platform: TargetPlatform.android);
const webDevice = Capabilities(platform: TargetPlatform.macOS, isWeb: true);
