import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';

/// The pages and sheets on the effects queue of [container], oldest first.
List<Destination> queuedDestinations(ProviderContainer container) => [
  for (final queued in container.read(effectsQueueProvider))
    if (queued.effect case DestinationEffect(:final destination)) destination,
];

/// What the page that shows [shown] asked to have opened, oldest first.
List<Destination> destinationsAskedBy(WidgetTester tester, Finder shown) =>
    queuedDestinations(
      ProviderScope.containerOf(tester.element(shown.first), listen: false),
    );
