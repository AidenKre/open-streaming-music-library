import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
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

  final _oneRun = AsyncMutex();

  /// Refetch server truth for the tracks of every take-server marker, or of
  /// [entryId]'s. A marker is deleted only when each refetch actually ran
  /// (refreshTracks returns false when offline, when a sync is in flight, or on
  /// failure); it survives with the tracks that are left. The tracks of a chunk
  /// are finished together with the search entries of their artists and albums,
  /// so an app that is stopped leaves none that the search does not find.
  /// Returns whether a marker was finished. One run at a time: `refreshTracks`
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
      // What an app that is stopped on the way asks for again.
      final groups = Queue.of(uuids.slices(TracksApi.lookupLimit));
      while (groups.isNotEmpty && ref.mounted) {
        final group = groups.removeFirst().toSet();
        final sync = ref.read(trackSyncProvider.notifier);
        final isRefreshed = await sync.refreshTracks(
          group,
          rebuildParentFts: false,
        );
        if (!isRefreshed) {
          // Read in halves, until the track that fails the read is alone.
          if (group.length > 1 && _canBeOneTrack(sync.lastFailure)) {
            group
                .slices((group.length + 1) ~/ 2)
                .toList()
                .reversed
                .forEach(groups.addFirst);
          }
          continue;
        }
        final entries = open
            .where((track) => group.contains(track.uuidId))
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

  /// Whether one track of a read can have failed it with [failure]: a fault of
  /// the server or an answer this app cannot read, not a wait or a connection.
  static bool _canBeOneTrack(Object? failure) => switch (failure) {
    FormatException() || MalformedBodyException() => true,
    ApiException(statusCode: 500, passesByItself: false) => true,
    _ => false,
  };
}
