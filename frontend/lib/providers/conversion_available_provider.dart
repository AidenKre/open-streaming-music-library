import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_service.dart';

/// Whether Convert is offered for a track of this source codec; null when it is
/// unknown, or for several tracks. The server converts, so a codec this device
/// cannot play is offered too. False while the server's capabilities load.
final conversionAvailableProvider = Provider.family<bool, String?>((
  ref,
  codec,
) {
  return canConvertTrack(
    isOffline: ref.watch(offlineModeProvider),
    appInfo: ref.watch(appInfoProvider).value,
    codec: codec,
  );
});
