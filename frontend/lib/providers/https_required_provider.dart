import 'package:flutter/foundation.dart';
import 'package:riverpod/riverpod.dart';

/// Whether this platform may reach another computer only over https.
final httpsRequiredProvider = Provider<bool>(
  (ref) => switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => true,
    _ => false,
  },
);
