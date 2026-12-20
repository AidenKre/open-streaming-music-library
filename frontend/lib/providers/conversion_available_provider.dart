import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether Convert is offered for a source codec: `canConvertTrack` over the
/// offline flag and the server's capabilities, and this device can decode the
/// codec (`CodecSupport.canDecode`). A null codec (unknown, or no one track)
/// is passed to both rules as it is. False while the capabilities load.
final conversionAvailableProvider = Provider.family<bool, String?>(
  (ref, codec) => throw UnimplementedError(),
);
