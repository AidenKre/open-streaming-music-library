import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_facts_repository.dart';
import 'package:riverpod/riverpod.dart';

final queueFactsRepositoryProvider = Provider<QueueFactsRepository>(
  (ref) => QueueFactsRepository(
    ref.watch(databaseProvider),
    ref.watch(queueRepositoryProvider),
  ),
);

/// Where the queue that plays comes from. Null without one, and until it is
/// read.
final queueOriginProvider = Provider.autoDispose<QueueOrigin?>(
  (ref) => throw UnimplementedError(),
);

/// The tracks after the current one. Null without a queue, and until they are
/// read.
final tracksToComeProvider = Provider.autoDispose<TracksToCome?>(
  (ref) => throw UnimplementedError(),
);

/// The track that a press on Next plays. Null when nothing follows, and until
/// it is read.
final nextTrackProvider = Provider.autoDispose<TrackUI?>(
  (ref) => throw UnimplementedError(),
);
