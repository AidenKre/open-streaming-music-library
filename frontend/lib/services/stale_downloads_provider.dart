import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// Downloaded tracks that changed on the server since they were downloaded
/// (audio, tags or artwork) and haven't been dismissed. A genuine Drift watch
/// filtered in SQL, so it re-emits on the next `/changes` upsert with no
/// manual "bump a version counter" plumbing.
final staleDownloadsProvider = StreamProvider<List<TrackUI>>((ref) {
  return ref.watch(browseRepositoryProvider).watchStaleDownloads();
});

/// Dismisses the changed downloads with the ids it is given, until their track
/// changes again.
final dismissStaleDownloadsProvider =
    Provider<Future<void> Function(Iterable<String> uuidIds)>(
      (ref) => ref.watch(databaseProvider).dismissStaleDownloads,
    );
