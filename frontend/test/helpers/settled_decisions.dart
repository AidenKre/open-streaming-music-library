import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:riverpod/riverpod.dart';

import 'run_async_until.dart';

/// Waits until no decision on a duplicate pair is being sent.
Future<void> decisionsSettled(ProviderContainer container) =>
    waitForEmission<Map<String, PairDecision>>(
      subscribe: (onValue) => container
          .listen(
            duplicatesDecisionsProvider,
            (_, now) => onValue(now),
            fireImmediately: true,
          )
          .close,
      matches: (now) => now.values.every((decision) => !decision.isBeingSent),
    );
