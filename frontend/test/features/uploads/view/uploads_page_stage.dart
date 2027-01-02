import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/features/uploads/viewmodel/upload_row_buttons.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/scenarios/fakes/uploads_fakes.dart' show uploadedFile;
import 'package:frontend/services/uploads/uploads_overview.dart'
    show UploadsAvailability, UploadsOverview;
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';

import '../../../helpers/activity_fakes.dart' show TestValue, testValue;
import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf;
import '../fake_uploads_commands.dart';

export '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;

/// The row of the file called [name], with the words and the buttons that the
/// app gives it on a computer. One that is [isSentElsewhere] comes from another
/// device, which sends it now.
UploadRowReady uploadRow(
  String name,
  UploadItemState state, {
  double? megabytes,
  String? errorCode,
  bool isSentElsewhere = false,
  UploadsAvailability availability = .available,
}) {
  final file = uploadedFile(
    name,
    state,
    megabytes: megabytes,
    errorCode: errorCode,
    isPickedHere: !isSentElsewhere,
    // One that the server had already was picked here and never sent.
    runId: state == .duplicate ? 'picked' : null,
  );
  final overview = UploadsOverview.of(
    availability: availability,
    otherDeviceSending: {if (isSentElsewhere) file.batchUuid},
  );
  final row = overview.rowFor(file);
  return UploadRowReady(
    id: 'id of $name',
    name: name,
    state: state,
    statusText: row.statusText,
    detailText: row.detailText,
    sizeText: row.sizeText,
    isSending: row.sending,
    needsAttention: row.needsAttention,
    buttons: uploadRowButtons(file, overview, hasFileManager: true),
  );
}

UploadRowReady waitingRow(String name) =>
    uploadRow(name, .allocated, megabytes: 30);

final reviewRow = uploadRow('Late Rain.mp3', .reviewReady, megabytes: 5.4);

/// The files of the approved pages, as the app words them and with every button
/// that they have.
List<UploadRowSlot> approvedRowsWhen(UploadsAvailability availability) => [
  for (final (name, state, megabytes, errorCode)
      in const <(String, UploadItemState, double, String?)>[
        ('Still Air.flac', .transferring, 18, null),
        ('Open Light.flac', .transferring, 24, null),
        ('Lantern Bus.flac', .allocated, 30, null),
        ('Late Rain.mp3', .reviewReady, 5.4, null),
        ('Winter Gate.flac', .failed, 41, 'storage_limit_exceeded'),
        ('Low Hour.flac', .imported, 29, null),
        ('Copper Sky.flac', .duplicate, 26, null),
      ])
    uploadRow(
      name,
      state,
      megabytes: megabytes,
      errorCode: errorCode,
      availability: availability,
    ),
];

final approvedRows = approvedRowsWhen(.available);

/// How much of each file has been sent, by its name.
const _sent = {
  'Still Air.flac': UploadSent(sizeText: '5.3 MB of 18 MB', fraction: 0.3),
  'Open Light.flac': UploadSent(sizeText: '19 MB of 24 MB', fraction: 0.78),
};

const _unknownSent = UploadSent(sizeText: null, fraction: null);

const _approvedCounts = <UploadFilter, int>{
  .all: 7,
  .uploading: 2,
  .waiting: 1,
  .toReview: 1,
  .failed: 1,
  .done: 2,
};

/// The list under [filter], which has as many rows as [counts] says.
UploadsState uploadsState({
  LoadStatus status = const ReadyStatus(),
  UploadFilter filter = .all,
  Map<UploadFilter, int> counts = _approvedCounts,
  bool isUploading = false,
  List<String> checkLines = const [],
  String? offReason,
  UploadStorageState? storage,
}) => UploadsState(
  status: status,
  filter: filter,
  chips: [
    for (final MapEntry(key: chip, value: count) in counts.entries)
      UploadChip(chip, count: count, isChosen: chip == filter),
  ],
  rowCount: counts[filter],
  isUploading: isUploading,
  checkLines: checkLines,
  offReason: offReason,
  storage: storage,
);

final approvedUploads = uploadsState(isUploading: true);

final loadingUploads = uploadsState(
  status: const LoadingStatus(),
  counts: const {},
);
final emptyUploads = uploadsState(
  status: const EmptyStatus(message: 'No uploads yet.'),
  counts: const {.all: 0},
);
final unreadableUploads = uploadsState(
  status: const ErrorStatus(
    message: "Couldn't read the list of uploads on this device.",
    canRetry: true,
  ),
  counts: const {},
);

UploadAddingState addingState({
  bool canAdd = true,
  bool offersAddFolder = true,
  bool isAdding = false,
  bool importWithoutReview = false,
  String? folderReadText,
  FolderQuestion? question,
}) => UploadAddingState(
  canAdd: canAdd,
  offReason: null,
  offersAddFolder: offersAddFolder,
  isAdding: isAdding,
  folderReadText: folderReadText,
  question: question,
  importWithoutReview: importWithoutReview,
);

UploadRunsState runsState([
  CancelRunQuestion? question,
  List<UploadRunEntry> runs = const [],
  List<UploadBatchEntry> others = const [],
]) => UploadRunsState(
  runs: runs,
  otherDeviceUploads: others,
  cancelQuestion: question,
);

/// An upload as a whole, which offers nothing unless it is said.
UploadRunEntry runEntry(
  String id, {
  String name = 'New Music',
  bool isFolder = true,
  String? statusText,
  String? tallyText,
  UploadRunProgress? progress,
  String? ignoredText,
  String? limitText,
  int? failedImports,
  bool isRetryingImports = false,
  bool offersReview = false,
  bool offersChooseFolder = false,
  bool offersCancel = false,
  bool offersDismiss = false,
}) => UploadRunEntry(
  id: id,
  name: name,
  isFolder: isFolder,
  statusText: statusText,
  tallyText: tallyText,
  progress: progress,
  ignoredText: ignoredText,
  limitText: limitText,
  failedImports: failedImports,
  isRetryingImports: isRetryingImports,
  offersReview: offersReview,
  offersChooseFolder: offersChooseFolder,
  offersCancel: offersCancel,
  offersDismiss: offersDismiss,
);

/// What the view models of the page say, set by the test.
class UploadsStage {
  UploadsStage({
    UploadsState? state,
    UploadAddingState? adding,
    UploadsNotice? notice,
    List<UploadRowSlot>? rows,
    UploadRunsState? runs,
  }) : state = testValue(state ?? approvedUploads),
       adding = testValue(adding ?? addingState()),
       notice = testValue(notice),
       rows = testValue(rows ?? approvedRows),
       runs = testValue(runs ?? runsState());

  final NotifierProvider<TestValue<UploadsState>, UploadsState> state;
  final NotifierProvider<TestValue<UploadAddingState>, UploadAddingState>
  adding;
  final NotifierProvider<TestValue<UploadsNotice?>, UploadsNotice?> notice;
  final NotifierProvider<TestValue<List<UploadRowSlot>>, List<UploadRowSlot>>
  rows;
  final NotifierProvider<TestValue<UploadRunsState>, UploadRunsState> runs;
  final sent = testValue(_sent);
  final commands = FakeUploadsCommands();

  /// The places whose row was asked for.
  final placesRead = <int>{};

  late final List<Override> overrides = [
    uploadsStateProvider.overrideWithBuild((ref, _) => ref.watch(state)),
    uploadAddingStateProvider.overrideWithBuild((ref, _) => ref.watch(adding)),
    uploadRunsStateProvider.overrideWithBuild((ref, _) => ref.watch(runs)),
    uploadsNoticeProvider.overrideWithBuild((ref, _) => ref.watch(notice)),
    uploadRowProvider.overrideWith((ref, place) {
      placesRead.add(place.index);
      return ref.watch(rows.select((rows) => rows[place.index]));
    }),
    uploadSentProvider.overrideWith(
      (ref, place) => switch (ref.watch(uploadRowProvider(place))) {
        UploadRowReady(:final name) => ref.watch(
          sent.select((sent) => sent[name] ?? _unknownSent),
        ),
        _ => _unknownSent,
      },
    ),
    uploadsCommandsProvider.overrideWithValue(commands),
    uploadAddingCommandsProvider.overrideWithValue(commands),
    uploadRunsCommandsProvider.overrideWithValue(commands),
    uploadsNoticeCommandsProvider.overrideWithValue(commands),
  ];

  /// Shows the page alone, in a window [width] wide and as high as all its rows
  /// need.
  Future<void> show(
    WidgetTester tester, {
    double width = 390,
    Widget page = const UploadsPage(),
  }) async {
    await pumpApp(
      tester,
      page,
      surface: Size(width, 2400),
      overrides: overrides,
      wrap: (page, overrides) => ProviderScope(
        key: UniqueKey(),
        overrides: overrides,
        child: CoverScope(
          covers: FakeCovers(),
          offline: TestOffline(false),
          child: osmlApp(.dark, page),
        ),
      ),
    );
    await tester.pump();
  }

  /// Has the view models of the page on the screen say [value] of [what].
  Future<void> change<T>(
    WidgetTester tester,
    NotifierProvider<TestValue<T>, T> what,
    T value,
  ) async {
    ProviderScope.containerOf(
      tester.element(find.byType(UploadsPage)),
    ).read(what.notifier).set(value);
    await tester.pump();
  }
}

/// The row of the file called [name].
Finder rowOf(String name) => find.byWidgetPredicate(
  (widget) => widget is JobRow && widget.title == name,
  description: 'the row of $name',
);

Finder buttonOf(String name, String label) =>
    find.descendant(of: rowOf(name), matching: buttonNamed(label));

Button uploadButton(WidgetTester tester, String label) =>
    tester.widget<Button>(buttonNamed(label));

/// The lines of text of the page, from the corner of it.
List<({String text, Rect rect})> uploadsLines(WidgetTester tester) =>
    linesOf(tester, find.byType(UploadsPage));

/// All that the page types, its lines one space apart.
String uploadsText(WidgetTester tester) =>
    uploadsLines(tester).map((line) => line.text).join(' ');

/// How often the page types [text].
int linesWith(WidgetTester tester, String text) =>
    text.allMatches(uploadsText(tester)).length;
