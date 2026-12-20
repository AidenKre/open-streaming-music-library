import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What this device offers. New code asks here instead of reading the
/// platform.
@immutable
class Capabilities {
  const Capabilities({
    required this.offersAddFolder,
    required this.supportsHover,
    required this.supportsRightClick,
    required this.supportsDockedQueue,
  });

  final bool offersAddFolder;
  final bool supportsHover;
  final bool supportsRightClick;
  final bool supportsDockedQueue;
}

/// The one place the answers are derived.
Capabilities capabilitiesFor(TargetPlatform platform) =>
    throw UnimplementedError();

/// The answers for the device the app runs on.
final capabilitiesProvider = Provider<Capabilities>(
  (ref) => throw UnimplementedError(),
);
