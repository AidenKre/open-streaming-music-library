import 'package:frontend/services/duplicates/duplicates_decisions.dart';
import 'package:riverpod/riverpod.dart';

import 'shown_states.dart';

/// Waits until no decision on a duplicate pair is being sent.
Future<void> decisionsSettled(ProviderContainer container) =>
    container.shows<Map<String, PairDecision>>(
      duplicatesDecisionsProvider,
      (now) => now.values.every((decision) => !decision.isBeingSent),
    );
