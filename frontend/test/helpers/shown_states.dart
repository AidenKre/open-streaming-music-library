import 'dart:async';

import 'package:riverpod/misc.dart' show ProviderListenable;
import 'package:riverpod/riverpod.dart';

import 'run_async_until.dart';

extension ShownStates on ProviderContainer {
  /// The first state of [provider] that [matches], from the one it has now on,
  /// or with [onlyChanges] from its next one on. [trigger] runs once the wait
  /// listens.
  ///
  /// Fails at once with the provider's error when it ends in one. Fails after
  /// [waitLimit] when no state matches, naming [provider] and the last state,
  /// as [describe] writes it.
  Future<S> shows<S>(
    ProviderListenable<S> provider,
    bool Function(S state) matches, {
    FutureOr<void> Function()? trigger,
    bool onlyChanges = false,
    String Function(S? state)? describe,
  }) {
    final threw = Completer<Never>();
    return waitForEmission<S>(
      subscribe: (onValue) => listen(
        provider,
        (_, state) => onValue(state),
        fireImmediately: !onlyChanges,
        onError: (error, stack) {
          if (!threw.isCompleted) threw.completeError(error, stack);
        },
      ).close,
      matches: matches,
      trigger: trigger,
      failure: threw.future,
      waitedFor: 'a state of $provider',
      describe: describe,
    );
  }
}
