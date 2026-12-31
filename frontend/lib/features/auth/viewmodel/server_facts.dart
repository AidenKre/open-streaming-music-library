import 'dart:async';

import 'package:frontend/features/auth/viewmodel/auth_state.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/services/session/server_address.dart';
import 'package:frontend/services/session_service.dart';

/// Asks a server for its public information, for the page that is open: the
/// one typed into the address field once the typing pauses, or the chosen one.
/// Only the newest question's answer counts, and only on the page it was asked
/// on.
mixin ServerFacts on ViewModel<AuthState> {
  static const _typingPause = Duration(milliseconds: 800);

  /// What the address field holds.
  String _typed = '';
  Timer? _waiting;
  int _newest = 0;

  /// For `build`.
  void startServerFacts() {
    ref.onDispose(_dropQuestion);
    listenSelf((previous, next) {
      if (previous.runtimeType != next.runtimeType) _dropQuestion();
    });
  }

  void typeAddress(String address) {
    final page = state;
    final typed = address.trim();
    if (page is! AuthConnect || typed == _typed) return;
    _dropQuestion();
    _typed = typed;
    state = page.withServer(null);
    if (isCompleteAddress(typed)) {
      _waiting = Timer(_typingPause, () => unawaited(askServer(typed)));
    }
  }

  /// The facts on the connect page, if its field still holds [address].
  ServerAnswered? factsAbout(String address) => switch (state) {
    AuthConnect(:final server) when address.trim() == _typed => server,
    _ => null,
  };

  Future<void> askServer(String address) async {
    final question = ++_newest;
    final answer = await ref.read(sessionServiceProvider).askServer(address);
    if (question != _newest || answer is! ServerAnswered) return;
    state = switch (state) {
      final AuthConnect page => page.withServer(answer),
      final AuthSignIn page => page.withServer(answer),
      final other => other,
    };
  }

  /// Ends the question that waits or is out, and empties the field.
  void _dropQuestion() {
    _waiting?.cancel();
    _newest++;
    _typed = '';
  }
}
