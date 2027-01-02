import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/riverpod.dart';

typedef DuplicatesReading = ({
  SyncLine syncLine,
  bool isOffline,
  ServerBlockedReason blocked,
  Map<String, PairDecision> decisions,
  DeviceTimeFormatter times,
});

/// The one provider the view model watches, so that no change reaches it while
/// its page is not drawn (see `keepWhileOpen`).
final duplicatesReadingProvider = Provider.autoDispose<DuplicatesReading>(
  (ref) => (
    syncLine: ref.watch(syncLineProvider),
    isOffline: ref.watch(offlineModeProvider),
    blocked: ref.watch(serverBlockedProvider),
    decisions: ref.watch(duplicatesDecisionsProvider),
    times: DeviceTimeFormatter(offsetAt: ref.watch(zoneOffsetProvider)),
  ),
);
