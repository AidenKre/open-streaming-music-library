import 'dart:async';
import 'dart:developer' as developer;

import 'package:riverpod/riverpod.dart';

/// Follows what the library says, one stream at a time.
class LibraryFollower<T> {
  LibraryFollower(
    this._onAnswer, {
    void Function(Object error, StackTrace stack) onFailure = _logFailure,
  }) : _onFailure = onFailure;

  final void Function(T answer) _onAnswer;
  final void Function(Object error, StackTrace stack) _onFailure;
  StreamSubscription<T>? _following;
  bool _isPaused = false;

  /// Follows [answers] from now on, or nothing. An answer of those before no
  /// longer comes.
  void follow(Stream<T>? answers) {
    unawaited(_following?.cancel());
    _following = answers?.listen(_onAnswer, onError: _onFailure);
    if (_isPaused) _following?.pause();
  }

  /// The next change of the library is read again.
  static void _logFailure(Object error, StackTrace stack) {
    // Only the type: an error's text can carry paths or SQL.
    developer.log('${error.runtimeType}', name: 'LibraryFollower');
  }

  /// Rests while nobody listens to the provider of [ref]. Its owner ends it.
  void restWith(Ref ref) => ref
    ..onCancel(pause)
    ..onResume(resume);

  void pause() {
    if (_isPaused) return;
    _isPaused = true;
    _following?.pause();
  }

  void resume() {
    if (!_isPaused) return;
    _isPaused = false;
    _following?.resume();
  }

  void dispose() => unawaited(_following?.cancel());
}
