import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:riverpod/riverpod.dart';

/// The pages and sheets on the effects queue of [container], oldest first.
List<Destination> queuedDestinations(ProviderContainer container) => [
  for (final queued in container.read(effectsQueueProvider))
    if (queued.effect case DestinationEffect(:final destination)) destination,
];
