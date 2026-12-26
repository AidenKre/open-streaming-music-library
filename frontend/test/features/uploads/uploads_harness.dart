import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/dto/upload_dtos.dart' show UploadUsage;
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/file_location.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_source_picker.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:riverpod/misc.dart' show Override, ProviderListenable;
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/devices.dart';
import '../../helpers/fake_upload_source_picker.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../ui/fake_uploads_controls.dart' show FakeUploadManager;

export 'package:frontend/features/uploads/uploads_viewmodel.dart';

/// The view models of the Uploads page over the product's own reads of a small
/// database, with what the app knows of runs and of the server set by the test,
/// and the upload manager, the panels and the file manager faked.
class UploadsHarness {
  UploadsHarness._(this.db, this.token, this._device);

  static Future<UploadsHarness> create({
    Capabilities device = macDevice,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase();
    return UploadsHarness._(db, await seedTestBinding(db), device);
  }

  final AppDatabase db;
  final String token;
  final Capabilities _device;
  final manager = FakeUploadManager();
  final picker = FakeUploadSourcePicker();
  final files = _RecordedFileLocation();

  /// How often the storage used was read again.
  int usageReads = 0;
  final _usage = testValue<UploadUsage?>(null);
  final _overview = testValue<UploadsOverview?>(uploadsOverview(const []));
  ProviderSubscription<Object?>? _page;

  /// One of the app: that of a sign-in.
  late final container = newContainer();

  /// [readsOverview]: the overview is made of what is stored, not [overview].
  ProviderContainer newContainer({
    List<Override> overrides = const [],
    bool readsOverview = false,
  }) => testContainer(
    db: db,
    overrides: [
      capabilitiesProvider.overrideWithValue(_device),
      uploadManagerProvider.overrideWithValue(manager),
      uploadSourcePickerProvider.overrideWithValue(picker),
      fileLocationProvider.overrideWithValue(files),
      uploadUsageProvider.overrideWith(
        () => _Usage(_usage, onRefresh: () => usageReads++),
      ),
      if (!readsOverview)
        uploadsOverviewProvider.overrideWith((ref) => ref.watch(_overview)),
      ...overrides,
    ],
  );

  set overview(UploadsOverview? value) =>
      container.read(_overview.notifier).set(value);

  /// What the server last said of the storage used.
  set usage(UploadUsage? value) => container.read(_usage.notifier).set(value);

  UploadsCommands get commands => container.read(uploadsCommandsProvider);
  UploadAddingCommands get adding =>
      container.read(uploadAddingCommandsProvider);
  UploadRunsCommands get runs => container.read(uploadRunsCommandsProvider);

  UploadAddingState get addingState =>
      container.read(uploadAddingStateProvider);
  UploadRunsState get runsState => container.read(uploadRunsStateProvider);
  String? get noticeTitle => container.read(uploadsNoticeProvider)?.title;

  /// Draws the page: its states live until [closePage].
  void openPage() => _page = container.listen(_drawnPage, (_, _) {});

  /// Waits until all that the page held has ended.
  Future<void> closePage() async {
    _page!.close();
    await container.pump();
  }

  bool get isAskingServer =>
      container.read(uploadsVisibilityProvider).visible.value;

  List<Destination> get destinations => [
    for (final queued in container.read(effectsQueueProvider))
      if (queued.effect case DestinationEffect(:final destination)) destination,
  ];

  Future<S> shows<S>(
    ProviderListenable<S> provider,
    bool Function(S state) matches,
  ) => container.shows(provider, matches);

  Future<UploadsState> showsList(bool Function(UploadsState state) matches) =>
      shows(uploadsStateProvider, matches);

  Future<UploadRowReady> row(
    int index, {
    UploadFilter filter = UploadFilter.all,
  }) async =>
      await shows(
            uploadRowProvider((filter: filter, index: index)),
            (slot) => slot is UploadRowReady,
          )
          as UploadRowReady;

  /// Waits until [count] panels in all were opened to pick files.
  Future<void> panelOpened({int count = 1}) =>
      turnsUntil(() => picker.picks == count, reason: 'panel $count');

  /// Waits until the manager was asked for [call].
  Future<void> called(String call) => turnsUntil(
    () => manager.calls.contains(call),
    reason: '$call, of ${manager.calls}',
  );

  Future<void> calledTimes(String call, int count) => turnsUntil(
    () => manager.calls.where((made) => made == call).length == count,
    reason: '$count times $call, of ${manager.calls}',
  );

  /// Waits until [count] pages in all were opened.
  Future<void> opened(int count) => turnsUntil(
    () => destinations.length == count,
    reason: '$count pages, of $destinations',
  );

  /// Waits until [count] files in all were shown in their folder.
  Future<void> fileShown(int count) =>
      turnsUntil(() => files.shown.length == count, reason: 'file $count');

  Future<UploadsNotice?> showsNotice(String title) =>
      shows(uploadsNoticeProvider, (notice) => notice?.title == title);

  /// Stores one upload, picked on this device unless [isPickedHere] is false.
  Future<void> store(
    String id,
    String state, {
    int index = 0,
    String? code,
    bool? retryable,
    bool isPickedHere = true,
    String? runId,
    String? parent,
  }) => db
      .into(db.uploadIntents)
      .insert(
        UploadIntentsCompanion.insert(
          itemUuid: id,
          batchUuid: 'batch-of-$id',
          selectionIndex: index,
          displayName: '$id.flac',
          lastState: state,
          lastErrorCode: Value(code),
          lastErrorRetryable: Value(retryable),
          expectedLength: const Value(4000000),
          expectedSha256: Value(isPickedHere ? 'ab' * 32 : null),
          sourcePath: Value(isPickedHere ? '/music/$id.flac' : null),
          runId: Value(runId),
          parentItemUuid: Value(parent),
          localBindingId: token,
          createdAt: index,
          updatedAt: index,
        ),
      );

  Future<void> changeState(String id, String state) =>
      (db.update(db.uploadIntents)..where((t) => t.itemUuid.equals(id))).write(
        UploadIntentsCompanion(lastState: Value(state)),
      );

  Future<void> remove(String id) =>
      (db.delete(db.uploadIntents)..where((t) => t.itemUuid.equals(id))).go();
}

extension ShownStates on ProviderContainer {
  /// The first state of [provider] that [matches]. Fails at once when the
  /// provider cannot be built.
  Future<S> shows<S>(
    ProviderListenable<S> provider,
    bool Function(S state) matches,
  ) {
    final threw = Completer<S>();
    final shown = waitForEmission<S>(
      subscribe: (onValue) => listen(
        provider,
        (_, state) => onValue(state),
        fireImmediately: true,
        onError: (error, stack) {
          if (!threw.isCompleted) threw.completeError(error, stack);
        },
      ).close,
      matches: matches,
    );
    return Future.any([threw.future, shown]);
  }
}

/// A file of the panel that need not be on disk.
FileUploadSource pickedFile(String name) =>
    FileUploadSource(path: '/picked/$name', displayName: name, length: 5);

final _drawnPage = Provider.autoDispose<void>((ref) {
  ref
    ..listen(uploadsStateProvider, (_, _) {})
    ..listen(uploadsCommandsProvider, (_, _) {})
    ..listen(uploadAddingStateProvider, (_, _) {})
    ..listen(uploadRunsStateProvider, (_, _) {})
    ..listen(uploadsNoticeProvider, (_, _) {});
});

class _RecordedFileLocation implements FileLocation {
  final shown = <String>[];
  ShowFileAnswer answer = ShowFileAnswer.fileMarked;

  @override
  Future<ShowFileAnswer> show(String path) async {
    shown.add(path);
    return answer;
  }
}

class _Usage extends UploadUsageNotifier {
  _Usage(this._given, {required this.onRefresh});

  final ProviderListenable<UploadUsage?> _given;

  final void Function() onRefresh;

  @override
  UploadUsage? build() => ref.watch(_given);

  @override
  Future<void> refresh() async => onRefresh();
}
