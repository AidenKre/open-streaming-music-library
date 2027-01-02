import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:riverpod/riverpod.dart';

/// The refresh button of a page, for its view model: it syncs the library, one
/// press at a time, after which the page reads again what a sync does not bring
/// by itself.
class LibraryRefresh {
  /// [ref] gives the view model's current ref: each `build` has a new one.
  /// [onEnd] is called after every sync, until the view model ends, with how
  /// that of the library ended: null when none did. [withHistory] syncs the
  /// listening history too, which alone brings the listens of other devices.
  LibraryRefresh(
    Ref Function() ref, {
    required void Function(SyncLine? end) onEnd,
    bool withHistory = false,
  }) : _ref = ref,
       _onEnd = onEnd,
       _withHistory = withHistory;

  final Ref Function() _ref;
  final void Function(SyncLine? end) _onEnd;
  final bool _withHistory;

  /// The sync that is under way.
  Future<void>? _running;

  /// Whether the sync of a press is under way.
  bool get isRunning => _running != null;

  /// Completes once the sync has ended, however it did. While that of an
  /// earlier press is under way it starts none and completes with that one.
  Future<void> press() => _running ??= _sync().then((end) {
    _running = null;
    if (_ref().mounted) _onEnd(end);
  });

  Future<SyncLine?> _sync() async {
    if (!_withHistory) return _syncLibrary();
    final history = _ref().read(historyRunnerProvider)
      ..request('refresh', bypassBackoff: true);
    final end = await _syncLibrary();
    await history.whenIdle();
    return end;
  }

  /// How the library sync ended: null when none did.
  Future<SyncLine?> _syncLibrary() async {
    final effects = _ref().read(effectsCommandsProvider);
    SyncLine? end;
    try {
      // A sync that runs already can have missed what the user waits for.
      end = await _ref()
          .read(trackSyncProvider.notifier)
          .syncFreshForUserAction();
      final isOnline = _ref().mounted && !_ref().read(offlineModeProvider);
      // No sync began, so no sync line tells of it.
      if (end == null && isOnline) {
        effects.showToast(ToastMessage(SyncFailedLine.sentence));
      }
    } catch (error) {
      // The sync line tells of a sync that began and failed.
      developer.log(
        'Library sync ended with ${error.runtimeType}',
        name: 'LibraryRefresh',
      );
    }
    return end;
  }
}
