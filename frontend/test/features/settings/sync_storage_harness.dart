import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/credential_storage_status.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/providers/credential_storage_status_provider.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/device_storage.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/services/uploads/upload_diagnostics.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:riverpod/misc.dart' show Override;
import 'package:riverpod/riverpod.dart' show ProviderSubscription;

import '../../helpers/activity_fakes.dart' show testValue;
import '../../helpers/fake_recents_pager.dart' as recents;
import '../../helpers/library_harness.dart';
import '../../helpers/no_server_api.dart';
import '../../helpers/test_zones.dart';
import '../../repositories/catalog_seed.dart';

/// The page Sync & storage over the product's own reads of a small library, in
/// [pacificZone]. What the page tells of the syncs, the sign-in and the uploads
/// is not known until a test sets it; only the sign-in has a value at the
/// start, as in the app.
class SyncStorageHarness extends LibraryHarness {
  SyncStorageHarness._(this._library, {required super.offline, this.address});

  /// [library] writes what is in the library, which is empty without it, and
  /// [address] is that of the server.
  static Future<SyncStorageHarness> open({
    Future<void> Function(CatalogSeed seed)? library,
    bool offline = false,
    String? address,
  }) async {
    final harness = SyncStorageHarness._(
      library,
      offline: offline,
      address: address,
    );
    await harness.start();
    harness.draw();
    return harness;
  }

  /// Listens to the page's state, as the view does, until [leave].
  void draw() => _view = container.listen(syncStorageStateProvider, (_, _) {});

  late ProviderSubscription<SyncStorageState> _view;

  /// The page is not drawn any more.
  Future<void> leave() async {
    _view.close();
    await container.pump();
  }

  final Future<void> Function(CatalogSeed seed)? _library;
  final String? address;

  // Synchronous: what a test adds is there when the setter returns.
  final _history = StreamController<HistoryDiagnostics>(sync: true);
  final _uploads = StreamController<UploadDiagnostics>(sync: true);
  final _uploadGroups = StreamController<Map<UploadGroup, int>?>(sync: true);
  final _cleanup = StreamController<int>(sync: true);
  final _changed = StreamController<List<TrackUI>>(sync: true);
  final _lastSyncs = testValue(LastSyncs());
  final _syncLine = testValue<SyncLine>(const NoSyncLine());
  final _volumeBytes = testValue<int?>(null);
  final signIn = ValueNotifier(
    const CredentialStorageStatus(CredentialStorageKind.secure),
  );
  final historyActions = FakeHistoryActions();

  @override
  Future<void> seed(CatalogSeed seed) async => _library?.call(seed);

  @override
  List<Override> get overrides => [
    if (address case final address?)
      sessionUrlProvider.overrideWithValue(address)
    else
      apiClientProvider.overrideWithValue(noServerApi()),
    zoneOffsetProvider.overrideWithValue(pacificZone),
    settingsProvider.overrideWithBuild((_, _) => const AppSettings()),
    downloadManagerProvider.overrideWithValue(ScenarioDownloads()),
    historyDiagnosticsProvider.overrideWith((_) => _history.stream),
    historyDiagnosticsActionsProvider.overrideWithValue(historyActions),
    credentialStorageStatusProvider.overrideWithValue(signIn),
    uploadDiagnosticsProvider.overrideWith((_) => _uploads.stream),
    uploadStateCountsProvider.overrideWith((_) => _uploadGroups.stream),
    ownedFileCleanupPendingCountProvider.overrideWith((_) => _cleanup.stream),
    staleDownloadsProvider.overrideWith((_) => _changed.stream),
    lastSyncsProvider.overrideWithBuild((ref, _) => ref.watch(_lastSyncs)),
    syncLineProvider.overrideWith((ref) => ref.watch(_syncLine)),
    downloadsVolumeBytesProvider.overrideWith((ref) => ref.watch(_volumeBytes)),
  ];

  SyncStorageState get state => container.read(syncStorageStateProvider);

  SyncStorageCommands get commands =>
      container.read(syncStorageCommandsProvider);

  SyncPartState part(SyncPart part) =>
      state.parts.singleWhere((shown) => shown.part == part);

  /// The first state that [matches]. Fails with the last one when none does.
  Future<SyncStorageState> shows(
    bool Function(SyncStorageState state) matches,
  ) => firstState(
    syncStorageStateProvider,
    matches,
    describe: (state) =>
        '${state?.recentSyncs.map(textOf)}, ${state?.usage?.trackCount} '
        'tracks, ${state?.largestAlbums?.albums.map(textOf)}',
  );

  set history(HistoryDiagnostics value) => _history.add(value);

  set cleanup(int pending) => _cleanup.add(pending);

  set changedDownloads(int count) => _changed.add([
    for (var i = 0; i < count; i++) recents.track('changed-$i'),
  ]);

  set lastSyncs(LastSyncs value) =>
      container.read(_lastSyncs.notifier).set(value);

  set syncLine(SyncLine value) => container.read(_syncLine.notifier).set(value);

  set volumeBytes(int? bytes) =>
      container.read(_volumeBytes.notifier).set(bytes);

  Future<void> setUploads(
    UploadDiagnostics value, [
    Map<UploadGroup, int>? groups,
  ]) async {
    _uploads.add(value);
    // What comes while the page is not up to date waits until it is.
    await container.pump();
    _uploadGroups.add(groups);
    await container.pump();
  }

  /// A download of [uuid] with [bytes] ends well.
  Future<void> finish(String uuid, {required int bytes}) async {
    await (db.update(db.tracks)..where((track) => track.uuidId.equals(uuid)))
        .write(TracksCompanion(fileSizeBytes: Value(bytes)));
    await finishDownload(uuid, quality: '192');
  }

  /// The question that waits for an answer.
  ConfirmPrompt? get question => container.read(activePromptProvider);

  PromptCommands get prompts => container.read(promptCommandsProvider);
}

/// The [line] as a person reads it, its facts between dots.
String textOf(LabelledFacts line) => '${line.label}: ${line.facts.join(' · ')}';

UploadDiagnostics uploads({
  int pending = 0,
  int quarantined = 0,
  int waitingForFolder = 0,
  int preparing = 0,
  int earlierSignIn = 0,
}) => UploadDiagnostics(
  pending: pending,
  quarantined: quarantined,
  waitingForFolder: waitingForFolder,
  preparing: preparing,
  earlierSignIn: earlierSignIn,
);

/// Records what the history service is asked for.
class FakeHistoryActions implements HistoryDiagnosticsActions {
  final calls = <String>[];

  /// What the next calls throw after they were recorded.
  Error? error;

  void _record(String call) {
    calls.add(call);
    if (error case final error?) throw error;
  }

  @override
  Future<void> retry() async => _record('retry');

  @override
  Future<void> keepServerVersion(HistoryServerEvent server) async =>
      _record('keep ${server.payload.eventUuid}@${server.revision}');
}
