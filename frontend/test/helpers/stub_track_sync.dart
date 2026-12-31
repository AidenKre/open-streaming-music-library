import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/providers/providers.dart';

/// A catalog sync that never runs: an empty state, and [sync] does nothing.
class StubTrackSync extends TrackSyncNotifier {
  @override
  Future<TrackSyncState> build() async => const TrackSyncState();

  @override
  Future<void> sync() async {}
}

/// A catalog sync the test steers: it starts in [initial], [set] moves it to
/// another state, and every call of [sync] and [syncFresh] is counted apart.
/// [onFresh] answers [syncFresh] (true when not given). A call of
/// [syncFreshForUserAction] is out until the test completes it.
class RecordingTrackSync extends TrackSyncNotifier {
  RecordingTrackSync({this.initial = const TrackSyncState(), this.onFresh});

  final TrackSyncState initial;
  final bool Function()? onFresh;

  /// Calls of [sync].
  int syncs = 0;

  /// Calls of [syncFresh].
  int freshSyncs = 0;

  /// Calls of [syncFreshForUserAction], oldest first.
  final userSyncs = <Completer<SyncLine?>>[];

  @override
  Future<TrackSyncState> build() async => initial;

  void set(TrackSyncState s) => state = AsyncData(s);

  @override
  Future<void> sync() async => syncs++;

  @override
  Future<bool> syncFresh() async {
    freshSyncs++;
    return onFresh?.call() ?? true;
  }

  @override
  Future<SyncLine?> syncFreshForUserAction() {
    final call = Completer<SyncLine?>();
    userSyncs.add(call);
    return call.future;
  }
}
