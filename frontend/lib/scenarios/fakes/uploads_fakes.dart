import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/scenarios/fakes/watched_value.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/file_location.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/uploads/dismissed_uploads.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

/// A file that was added, called [name], which is its id too. One that was not
/// picked here was added on another device.
UploadIntentRecord uploadedFile(
  String name,
  UploadItemState state, {
  double? megabytes,
  String? errorCode,
  bool isPickedHere = true,
  String? runId,
}) => _file(
  name,
  state,
  bytes: megabytes == null ? null : (megabytes * 1024 * 1024).round(),
  errorCode: errorCode,
  isPickedHere: isPickedHere,
  runId: runId,
);

UploadIntentRecord _file(
  String name,
  UploadItemState state, {
  required int? bytes,
  String? errorCode,
  required bool isPickedHere,
  required String? runId,
}) => UploadIntentRecord(
  itemUuid: name,
  batchUuid: 'batch of ${runId ?? name}',
  parentItemUuid: null,
  selectionIndex: 0,
  displayName: name,
  lastState: state.wireName,
  lastErrorCode: errorCode,
  operationUuid: null,
  transferOperationUuid: null,
  reviewGeneration: null,
  draftJson: null,
  localBindingId: 'scenario',
  createdAtMs: 0,
  updatedAtMs: 0,
  expectedLength: bytes,
  expectedSha256: isPickedHere ? 'ab' * 32 : null,
  descriptor: null,
  runId: runId,
  sourcePath: isPickedHere ? '/music/$name' : null,
);

/// The folder [label] of [count] files, which was added at once. Its files name
/// [runId].
UploadRun uploadedFolder(
  String runId, {
  required String label,
  required int count,
}) => UploadRun(
  runId: runId,
  localBindingId: 'scenario',
  kind: UploadRunKind.folder,
  label: label,
  rootPath: null,
  autoImport: false,
  state: UploadRunState.sending,
  filesFound: count,
  bytesFound: null,
  filesPrepared: count,
  alreadyOnServer: 0,
  leftOut: 0,
  notSentLimit: null,
  createdAt: 0,
  updatedAt: 0,
);

/// Uploads in memory, of which nothing moves by itself.
class ScenarioUploads implements UploadManager {
  ScenarioUploads({
    List<UploadIntentRecord> files = const [],
    List<UploadRun> runs = const [],
    Map<String, double> sentMegabytes = const {},
    this.isOffline = false,
    this.isServerSilent = false,
    this.isUnreadable = false,
    this.usage = const UploadUsage(limit: SizeLimitUnknown()),
    Set<String> sendingElsewhere = const {},
  }) : _files = WatchedValue(files),
       _runs = runs,
       otherDeviceSending = ValueNotifier({
         for (final name in sendingElsewhere) 'batch of $name',
       }) {
    sentMegabytes.forEach(send);
  }

  final WatchedValue<List<UploadIntentRecord>> _files;
  final List<UploadRun> _runs;
  final _sent = <String, ValueNotifier<int?>>{};

  final bool isOffline;

  /// Whether the server does not answer, though there is a network.
  final bool isServerSilent;

  /// Whether the list cannot be read, from the next try on.
  bool isUnreadable;

  /// What the server says of the room and of its work.
  final UploadUsage usage;

  /// What the person picks in the next panel; nothing is that one cancelled.
  UploadSelection picked = const UploadSelection(sources: [], unavailable: []);

  List<Override> get overrides => [
    uploadManagerProvider.overrideWithValue(this),
    uploadsApiProvider.overrideWithValue(_Api(this)),
    uploadStateCountsProvider.overrideWith(
      (_) => isUnreadable
          ? Stream.error(StateError('no list'))
          : _files.watch().map((files) => _counted(files, _groupOf)),
    ),
    uploadRunCountsProvider.overrideWith(
      (_) => _files.watch().map(
        (files) => {
          for (final run in _runs)
            run.runId: _counted(
              files.where((file) => file.runId == run.runId),
              (file) => file.state,
            ),
        },
      ),
    ),
    uploadRunsProvider.overrideWith((_) => Stream.value(_runs)),
    dismissedUploadsProvider.overrideWithBuild((_, _) => const {}),
    uploadTallyReadsProvider.overrideWith(
      (_) async => UploadTallyReads(
        batchRuns: {
          for (final run in _runs) 'batch of ${run.runId}': run.runId,
        },
        selfCancelled: const {},
        batchesRead: batches.value.keys.toSet(),
      ),
    ),
    uploadsListReadsProvider.overrideWithValue(_ListReads(this)),
    findUploadProvider.overrideWithValue(
      (id) async => _files.value.where((it) => it.itemUuid == id).firstOrNull,
    ),
    uploadsFeatureProvider.overrideWith(
      (_) async =>
          const AdvertisedFeature(UploadsFeature(version: 1), fromCache: false),
    ),
    appIsInFrontProvider.overrideWithBuild((_, _) => true),
    offlineModeProvider.overrideWithBuild((_, _) => isOffline),
    streamsUnavailableNowProvider.overrideWithValue(
      isOffline || isServerSilent,
    ),
    serverBlockedProvider.overrideWithValue(ServerBlockedReason.none),
    settingsProvider.overrideWithBuild((_, _) => const AppSettings()),
    // Storing a setting never ends, and until it does the page shows the new
    // value.
    sharedPreferencesProvider.overrideWith((_) => Completer<Never>().future),
    uploadSourcePickerProvider.overrideWithValue(_Picker(this)),
    fileLocationProvider.overrideWithValue(const _FileLocation()),
  ];

  static Map<K, int> _counted<K>(
    Iterable<UploadIntentRecord> files,
    K Function(UploadIntentRecord file) keyOf,
  ) {
    final counts = <K, int>{};
    for (final file in files) {
      counts.update(keyOf(file), (n) => n + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  static UploadGroup _groupOf(UploadIntentRecord file) {
    if (isServerRefusedReview(file.state, file.lastErrorCode)) {
      return const RefusedReviewUploads();
    }
    return file.state == .onOtherDevice && !file.bytesOnThisDevice
        ? OtherDeviceUploads(file.batchUuid)
        : SameStateUploads(file.state);
  }

  /// [megabytes] in all of the file [name] are sent.
  void send(String name, double megabytes) =>
      progressOf(name).value = (megabytes * 1024 * 1024).round();

  /// The file [name] is in another [state] from here on.
  void move(String name, UploadItemState state, {String? errorCode}) =>
      _setFiles([
        for (final file in _files.value)
          file.itemUuid == name
              ? _file(
                  name,
                  state,
                  bytes: file.expectedLength,
                  errorCode: errorCode,
                  isPickedHere: file.bytesOnThisDevice,
                  runId: file.runId,
                )
              : file,
      ]);

  void _setFiles(List<UploadIntentRecord> files) {
    _files.value = files;
    batches.value = _batchesNow;
  }

  @override
  final ValueNotifier<Set<String>> otherDeviceSending;

  @override
  final ValueListenable<Set<String>> preparationsWaitingForServer =
      ValueNotifier(const {});

  @override
  late final ValueNotifier<Map<String, UploadBatch>> batches = ValueNotifier(
    _batchesNow,
  );

  Map<String, UploadBatch> get _batchesNow => {
    for (final run in _runs) 'batch of ${run.runId}': _batchOf(run),
  };

  UploadBatch _batchOf(UploadRun run) {
    final counts = _counted(
      _files.value.where((file) => file.runId == run.runId),
      (file) => file.state,
    );
    int count(List<UploadItemState> states) =>
        states.fold(0, (sum, state) => sum + (counts[state] ?? 0));
    return UploadBatch(
      batchUuid: 'batch of ${run.runId}',
      label: run.label,
      createdAt: 0,
      updatedAt: 0,
      itemCount: count(UploadItemState.values),
      stateCounts: {
        for (final MapEntry(key: state, value: n) in counts.entries)
          state.wireName: n,
      },
      itemsPath: '',
      tally: UploadTally(
        imported: count([.imported]),
        skipped: count([.duplicate]),
        needReview: count([.reviewReady, .duplicateConflict]),
        failed: count([.failed]),
        waitingToCheck: count([.validating]),
        queued: count([.allocated]),
        uploading: count([.transferring, .receiving]),
        importing: count([.committing]),
        cancelled: count([.cancelled]),
        expired: count([.expired]),
      ),
    );
  }

  @override
  ValueNotifier<int?> progressOf(String itemUuid) =>
      _sent.putIfAbsent(itemUuid, () => ValueNotifier(null));

  @override
  void pollNow() {}

  @override
  Future<AddFilesResult> addFiles(
    List<FileUploadSource> sources, {
    void Function()? onRunStored,
  }) async {
    _setFiles([
      for (final source in sources)
        _file(
          source.displayName,
          .allocated,
          bytes: source.length,
          isPickedHere: true,
          runId: null,
        ),
      ..._files.value,
    ]);
    onRunStored?.call();
    return const AddFilesResult(batchUuids: [], leftOut: []);
  }

  @override
  Future<void> cancel(String itemUuid) async => move(itemUuid, .cancelled);

  @override
  Future<void> cancelRun(String runId) async {
    for (final file in _files.value) {
      if (file.runId == runId &&
          UploadStateGroup.waitingForBytes.contains(file.state)) {
        move(file.itemUuid, .cancelled);
      }
    }
  }

  @override
  Future<void> dismiss(String itemUuid) async => _setFiles([
    for (final file in _files.value)
      if (file.itemUuid != itemUuid) file,
  ]);

  @override
  Future<RetryOutcome> retry(String itemUuid) async {
    move(itemUuid, .allocated);
    return .accepted;
  }

  @override
  Future<ReselectOutcome> reselect(
    String itemUuid,
    FileUploadSource source,
  ) async => uploadAnyway(itemUuid);

  @override
  Future<ReselectOutcome> uploadAnyway(
    String itemUuid, {
    FileUploadSource? picked,
  }) async {
    move(itemUuid, .allocated);
    return .accepted;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ListReads implements UploadsListReads {
  const _ListReads(this._uploads);

  final ScenarioUploads _uploads;

  @override
  Stream<List<UploadIntentRecord>> watchPage({
    required int offset,
    required int limit,
    UploadFilter filter = .all,
  }) => _uploads._files.watch().map(
    (files) => files
        .where(
          (file) =>
              filter == .all || ScenarioUploads._groupOf(file).chip == filter,
        )
        .skip(offset)
        .take(limit)
        .toList(),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api implements UploadsApi {
  const _Api(this._uploads);

  final ScenarioUploads _uploads;

  @override
  Future<UploadUsage> usage({Future<void>? abortTrigger}) async =>
      _uploads.usage;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker implements UploadSourcePicker {
  const _Picker(this._uploads);

  final ScenarioUploads _uploads;

  @override
  Future<UploadSelection> pick() async => _uploads.picked;

  @override
  Future<UploadSelection> pickOne() async => _uploads.picked;

  @override
  Future<String?> pickFolder() async => null;
}

class _FileLocation implements FileLocation {
  const _FileLocation();

  @override
  Future<ShowFileAnswer> show(String path) async => .fileMarked;
}
