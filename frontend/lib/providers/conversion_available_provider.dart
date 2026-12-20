import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_service.dart';

/// Whether Convert is offered for a track of this source codec. A null codec
/// (unknown, or no one track) is not refused for being null. False while the
/// server's capabilities load.
final conversionAvailableProvider = Provider.family<bool, String?>((
  ref,
  codec,
) {
  if (!ref.watch(codecSupportProvider).canDecode(codec)) return false;
  return canConvertTrack(
    isOffline: ref.watch(offlineModeProvider),
    appInfo: ref.watch(appInfoProvider).value,
    codec: codec,
  );
});
