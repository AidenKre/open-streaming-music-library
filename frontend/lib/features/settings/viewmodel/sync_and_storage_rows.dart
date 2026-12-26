import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/cover_cache_status.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/library_sync_request.dart';
import 'package:riverpod/riverpod.dart';

/// The rows of Sync & storage in display order, those of other features among
/// them.
final syncAndStorageRowsProvider = Provider.autoDispose<List<SettingsRow>>((
  ref,
) {
  listenForArrivals(
    ref,
    const OpenSettings(),
    () => ref.read(coverCacheStatusProvider.notifier).readAgain(),
  );
  final contributed = ref.watch(contributedSettingsRowsProvider);
  final isOffline = ref.watch(offlineModeProvider);
  return [
    _historyRow(
      ref.watch(historyDiagnosticsProvider).value,
      isOffline: isOffline,
    ),
    ...?contributed[SettingsSection.syncAndStorage],
    _libraryRow(
      ref.watch(librarySyncRequestProvider),
      isOffline: isOffline,
      onPressed: () => ref.read(librarySyncRequestProvider.notifier).syncNow(),
    ),
    if (ref.watch(coverCacheStatusProvider) case final covers?)
      _coversRow(
        covers,
        onPressed: () => ref.read(coverCacheStatusProvider.notifier).clear(),
      ),
  ];
});

/// [state] is null while it is not known.
LinkRow _historyRow(HistoryDiagnostics? state, {required bool isOffline}) =>
    LinkRow(
      id: 'syncAndStorage.history',
      title: 'History sync',
      subtitle: state?.summary(isOffline: isOffline),
      keywords: const ['listens', 'plays'],
      label: 'Details',
      destination: const OpenSyncDiagnostics(),
    );

ActionRow _libraryRow(
  SyncLine line, {
  required bool isOffline,
  required void Function() onPressed,
}) => ActionRow(
  id: 'syncAndStorage.library',
  title: 'Library sync',
  subtitle: line is SyncingLine ? line.message : null,
  keywords: const ['Sync now', 'refresh'],
  label: 'Sync now',
  isRunning: line is SyncingLine,
  lockedReason: switch (line) {
    _ when isOffline => unavailableOfflineMessage,
    ServerRestoredLine(:final message) => message,
    NoSyncLine() ||
    SyncingLine() ||
    SyncFailedLine() ||
    SyncRefusedLine() ||
    ListensRestoredLine() => null,
  },
  failure: switch (line) {
    SyncFailedLine(:final message) ||
    SyncRefusedLine(:final message) => message,
    NoSyncLine() ||
    SyncingLine() ||
    ServerRestoredLine() ||
    ListensRestoredLine() => null,
  },
  onPressed: onPressed,
);

ActionRow _coversRow(
  CoverCacheStatus status, {
  required void Function() onPressed,
}) => ActionRow(
  id: 'syncAndStorage.covers',
  title: 'Cover cache',
  subtitle: 'Downloaded covers stay',
  keywords: const [
    'artwork',
    'pictures',
    'storage',
    'clear cache',
    'space',
    'room',
    'size',
  ],
  label: 'Clear',
  value: switch (status.bytes) {
    null => null,
    final bytes => formatBytesBriefly(bytes),
  },
  isRunning: status.isClearing,
  failure: status.clearFailed ? "Couldn't clear the cover cache." : null,
  onPressed: onPressed,
);
