import 'dart:async';
import 'dart:developer' as developer;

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
  bool _isOut = false;

  /// Does nothing while the sync of an earlier press is under way.
  void press() {
    if (!_isOut) unawaited(_sync());
  }

  Future<void> _sync() async {
    _isOut = true;
    try {
      // A sync that runs already can have missed what the user waits for.
      await _ref().read(trackSyncProvider.notifier).syncFreshForUserAction();
    } catch (error) {
      // The sync line tells of a sync that began and failed.
      developer.log(
        'Library sync ended with ${error.runtimeType}',
        name: 'LibraryRefresh',
      );
    }
    _isOut = false;
    if (_ref().mounted) _onEnd();
  }
}
