import 'dart:developer' as developer;

import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:riverpod/riverpod.dart';

/// The library sync for the place where the user asks for one: [SyncingLine]
/// from the press on, and [SyncFailedLine] also when the request ended before
/// any sync could begin.
class LibrarySyncRequest extends Notifier<SyncLine> {
  /// Whether a request has not ended yet.
  bool _isRunning = false;

  /// Whether the last request ended without a sync, and none ran since.
  bool _endedWithoutSync = false;

  @override
  SyncLine build() {
    final line = ref.watch(syncLineProvider);
    if (line is! NoSyncLine && line is! ListensRestoredLine) {
      _endedWithoutSync = false;
    }
    // Until the sync begins, only this knows that one was asked for.
    if (_isRunning) ref.keepAlive();
    if (ref.watch(offlineModeProvider) || line is ServerRestoredLine) {
      return line;
    }
    if (_isRunning) return const SyncingLine();
    return _endedWithoutSync ? const SyncFailedLine() : line;
  }

  /// Starts one sync. Does nothing offline, while one runs or was asked for,
  /// and when only a reset of this device can help.
  Future<void> syncNow() async {
    if (_isRunning ||
        ref.read(offlineModeProvider) ||
        state is SyncingLine ||
        state is ServerRestoredLine) {
      return;
    }
    _isRunning = true;
    _endedWithoutSync = false;
    ref.invalidateSelf();
    SyncLine? end;
    try {
      end = await ref.read(trackSyncProvider.notifier).syncFreshForUserAction();
    } catch (error) {
      developer.log(
        'Library sync ended with ${error.runtimeType}',
        name: 'LibrarySyncRequest',
      );
    }
    if (!ref.mounted) return;
    _isRunning = false;
    _endedWithoutSync = end == null && !ref.read(offlineModeProvider);
    ref.invalidateSelf();
  }
}

final librarySyncRequestProvider =
    NotifierProvider.autoDispose<LibrarySyncRequest, SyncLine>(
      LibrarySyncRequest.new,
    );
