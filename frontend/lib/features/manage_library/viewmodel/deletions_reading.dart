import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/api/api_exception.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/gated_send.dart';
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
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/library_tools_pages.dart';
import 'package:frontend/services/live_value.dart';
import 'package:frontend/services/server_binding_gate.dart';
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
    error is BindingNotVerified ||
    error is NetworkException ||
    error is TokenWithheldException ||
    error is TimeoutException;

/// The receipt [id] with its tracks, asked of the server once while the page is
/// open, also when that failed, unless it is invalidated. One that failed for
/// want of a connection is asked for again once the app is online again or the
/// server is verified.
final receiptJobProvider = FutureProvider.autoDispose.family<DeleteJob, String>(
  (ref, id) async {
    keepWhileOpen(ref, const OpenDeletionJobs());
    final closed = Completer<void>();
    ref.onDispose(closed.complete);
    final api = ref.watch(libraryToolsApiProvider);
    try {
      final job = await api.getJob(
        id,
        abortTrigger: closed.future,
        waitForBinding: false,
      );
      return DeleteJob.fromDto(job, const []);
    } on Object catch (error) {
      if (ref.mounted && isForWantOfConnection(error)) {
        ref.listen(offlineModeProvider, (_, isOffline) {
          if (!isOffline) ref.invalidateSelf();
        });
        // While the server is verified, that wait would end at once.
        if (!ref.read(serverBindingGateProvider).isVerifiedNow) {
          ReloadWhenVerified(
            whenVerified: api.whenVerified,
            onVerified: () {
              if (ref.mounted) ref.invalidateSelf();
            },
          ).arm();
        }
      }
      rethrow;
    }
  },
  retry: (_, _) => null,
);
