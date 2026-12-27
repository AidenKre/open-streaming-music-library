import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tells the app that the fonts changed, as the engine does.
Future<void> reportChangedFonts() => TestDefaultBinaryMessengerBinding
    .instance
    .defaultBinaryMessenger
    .handlePlatformMessage(
      SystemChannels.system.name,
      SystemChannels.system.codec.encodeMessage({'type': 'fontsChange'}),
      null,
    );
