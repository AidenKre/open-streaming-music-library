import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/api/api_exception.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/live_value.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the deletions and of the connection.
typedef DeletionsReading = ({
  Map<String, DeleteJob> jobs,
  Set<String> acknowledged,
  bool isOffline,
  ServerBlockedReason blocked,
  DeviceTimeFormatter times,
});

final deletionsReadingProvider = Provider.autoDispose<DeletionsReading>((ref) {
  final manager = ref.watch(deleteJobsManagerProvider);
  return (
    jobs: liveValue(ref, manager.jobs),
    acknowledged: liveValue(ref, manager.acknowledged),
    isOffline: ref.watch(offlineModeProvider),
    blocked: ref.watch(serverBlockedProvider),
    times: DeviceTimeFormatter(offsetAt: ref.watch(zoneOffsetProvider)),
  );
});

/// Why the tracks of a receipt could not be read when it was last opened, by
/// its id. A change of the map reaches the listeners.
final receiptFailuresProvider =
    Provider.autoDispose<Map<String, FollowFailure>>((ref) {
      final failures = <String, FollowFailure>{};
      final heard = ref.watch(deleteJobsManagerProvider).followFailed.listen((
        failed,
      ) {
        failures[failed.operationUuid] = failed.reason;
        ref.notifyListeners();
      });
      ref.onDispose(heard.cancel);
      return failures;
    });

/// The tracks of deletions as the library on this device had them when they
/// were first asked for: a deletion takes them out of it.
class DeletedTracks {
  DeletedTracks._(this._library, this._onChange);

  final BrowseRepository _library;
  final void Function() _onChange;
  final _asked = <String>{};
  final _read = <String, TrackUI?>{};

  TrackUI? operator [](String uuid) => _read[uuid];

  /// Whether the library was asked for [uuid] and has answered.
  bool isLookedUp(String uuid) => _read.containsKey(uuid);

  /// Reads those of [uuids] that were not asked for yet, or could not be read.
  Future<void> lookUp(Iterable<String> uuids) async {
    final wanted = uuids.where(_asked.add).toList();
    if (wanted.isEmpty) return;
    final List<TrackUI> found;
    try {
      found = await _library.getTracksByUuids(wanted);
    } on Object catch (error) {
      developer.log('${error.runtimeType}', name: 'DeletedTracks');
      _asked.removeAll(wanted);
      return;
    }
    _read
      ..addAll({for (final uuid in wanted) uuid: null})
      ..addAll({for (final track in found) track.uuidId: track});
    _onChange();
  }
}

/// It tells its listeners of every change, though it stays the same object.
final deletedTracksProvider = Provider.autoDispose<DeletedTracks>(
  (ref) => DeletedTracks._(ref.watch(browseRepositoryProvider), () {
    if (ref.mounted) ref.notifyListeners();
  }),
);

/// Whether [error] says that the server was not reached.
bool isForWantOfConnection(Object error) =>
    error is NetworkException ||
    error is TokenWithheldException ||
    error is TimeoutException;

/// The receipt [id] with its tracks, asked of the server once while the page is
/// open, also when that failed. One that failed for want of a connection is
/// asked for again once the app is online again.
final receiptJobProvider = FutureProvider.autoDispose.family<DeleteJob, String>(
  (ref, id) async {
    keepWhileOpen(ref, const OpenDeletionJobs());
    final closed = Completer<void>();
    ref.onDispose(closed.complete);
    try {
      final job = await ref
          .watch(libraryToolsApiProvider)
          .getJob(id, abortTrigger: closed.future);
      return DeleteJob.fromDto(job, const []);
    } on Object catch (error) {
      if (ref.mounted && isForWantOfConnection(error)) {
        ref.listen(offlineModeProvider, (_, isOffline) {
          if (!isOffline) ref.invalidateSelf();
        });
      }
      rethrow;
    }
  },
  retry: (_, _) => null,
);
