import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// The refresh button of a page, for its view model: one library sync at a
/// time, after which the page reads again what a sync does not bring by itself.
class LibraryRefresh {
  /// [ref] gives the view model's current ref: each `build` has a new one.
  /// [onEnd] is called after every sync, however it ended, until the view model
  /// ends.
  LibraryRefresh(Ref Function() ref, {required void Function() onEnd})
    : _ref = ref,
      _onEnd = onEnd;

  final Ref Function() _ref;
  final void Function() _onEnd;

  /// The sync that is under way.
  Future<void>? _running;

  /// Completes once the sync has ended, however it did. While that of an
  /// earlier press is under way it starts none and completes with that one.
  Future<void> press() => _running ??= _sync().whenComplete(() {
    _running = null;
    if (_ref().mounted) _onEnd();
  });

  Future<void> _sync() async {
    final effects = _ref().read(effectsCommandsProvider);
    try {
      // A sync that runs already can have missed what the user waits for.
      final end = await _ref()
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
  }
}
