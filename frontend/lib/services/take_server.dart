import 'package:collection/collection.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:riverpod/riverpod.dart';

/// Reads the server's version of the tracks of the edits that were given up
/// ([AppDatabase.markTakeServer]) and finishes those.
class TakeServer {
  TakeServer({required this.db, required this.binding, required this.ref});

  final AppDatabase db;
  final ServerBindingRepository binding;
  final Ref ref;

  /// How many tracks are read before those of them that were read are finished:
  /// what an app that is stopped on the way asks for again.
  static const chunkSize = 50;

  final _oneRun = AsyncMutex();

  /// Refetch server truth for the tracks of every take-server marker, or of
  /// [entryId]'s. A marker is deleted only when each refetch actually ran
  /// (refreshTrack returns false when offline, when a sync is in flight, or on
  /// failure); it survives with the tracks that are left. The tracks of a chunk
  /// are finished together with the search entries of their artists and albums,
  /// so an app that is stopped leaves none that the search does not find.
  /// Returns whether a marker was finished. One run at a time: `refreshTrack`
  /// does not read beside another.
  Future<bool> finish({int? entryId}) =>
      _oneRun.run(() => _readAndFinish(entryId));

  Future<bool> _readAndFinish(int? entryId) async {
    final open = await db.tracksToTakeFromServer(entryId: entryId);
    // The reap is fenced by the binding the refetches started under; a reset
    // in between makes it a no-op (swallowed: nothing left to reap).
    final token = (await binding.current())?.localBindingId;
    if (open.isEmpty || token == null) return false;
    final uuids = {for (final track in open) track.uuidId};
    var finished = false;
    try {
      for (final chunk in uuids.slices(chunkSize)) {
        final read = <String>{};
        for (final uuid in chunk) {
          if (!ref.mounted) break;
          final isRefreshed = await ref
              .read(trackSyncProvider.notifier)
              .refreshTrack(uuid, rebuildParentFts: false);
          if (isRefreshed) read.add(uuid);
        }
        if (read.isEmpty) continue;
        final entries = open
            .where((track) => read.contains(track.uuidId))
            .groupSetsBy((track) => track.entryId);
        await binding.runFenced(token, () async {
          for (final MapEntry(key: entryId, value: tracks) in entries.entries) {
            final gone = await db.finishTakeServer(entryId, {
              for (final track in tracks) track.uuidId,
            });
            finished = finished || gone;
          }
          // Always, for a run that was stopped can have stored a track of this
          // chunk already: this one then finds nothing new in it.
          await db.rebuildParentFtsIndexes();
        });
      }
    } on BindingFencedException {
      // Reset (or re-bind) since the refetches started: leave the new store be.
    }
    return finished && ref.mounted;
  }
}
