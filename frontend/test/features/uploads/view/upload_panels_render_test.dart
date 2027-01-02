import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'upload_children_page_stage.dart';
import 'uploads_page_stage.dart';

/// The folder question, the panels and the files of an archive, in the frame of
/// the app and with the sample content of the approved pages.
void main() {
  setUpAll(loadAppFonts);

  _sentTests();
  _sheetTests();
  _panelTests();
  _childrenTests();
}

final _run = runEntry(
  'run',
  progress: const UploadRunProgress(done: 4, total: 7),
  ignoredText: '3 other files ignored',
  limitText: storageLimitFileText,
  failedImports: 1,
  offersCancel: true,
);

const _storage = UploadStorageState(
  libraryText: '49.99 GB of 50 GB',
  usedFraction: 0.9998,
  batchText: '164 MB',
  roomLeftText: '12 MB',
);

UploadsStage _sending() => UploadsStage(
  state: uploadsState(isUploading: true, storage: _storage),
  runs: runsState(null, [_run]),
);

UploadsStage _nothingSent({
  UploadAddingState? adding,
  UploadRunsState? runs,
  UploadStorageState? storage,
}) => UploadsStage(
  state: uploadsState(
    status: const EmptyStatus(message: 'No uploads yet.'),
    counts: const {.all: 0},
    storage: storage,
  ),
  rows: const [],
  adding: adding,
  runs: runs,
);

Future<void> _draw(
  WidgetTester tester,
  Widget child, {
  required Destination opened,
  required String page,
  required String name,
  required List<Override> overrides,
  String theme = 'dark',
  Future<void> Function()? prepare,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  child,
  page: page,
  name: name,
  theme: theme,
  overrides: overrides,
  prepare: (_) async {
    ProviderScope.containerOf(
        tester.element(find.byWidget(child)),
      ).read(navigationCommandsProvider)
      ..open(const OpenSettings(), tab: .library)
      ..open(const OpenUploads())
      ..open(opened);
    await tester.pump();
    await prepare?.call();
  },
  expectDrawn: expectDrawn,
);

void _sentTests() {
  for (final theme in ['dark', 'light']) {
    testWidgets('an upload that is sent, $theme', (tester) async {
      await _draw(
        tester,
        const UploadsPage(),
        opened: const OpenUploads(),
        page: 'uploads',
        name: theme == 'dark' ? 'sending' : 'sending_light',
        theme: theme,
        overrides: _sending().overrides,
        expectDrawn: (window) {
          expect(linesWith(tester, '4 of 7 done'), 1);
          expect(
            linesWith(tester, 'STORAGE LIMIT'),
            window == wideWindow ? 1 : 0,
          );
        },
      );
    });
  }
}

void _sheetTests() {
  for (final (name, another) in const [
    ('question', null),
    ('another', anotherFolderText),
  ]) {
    testWidgets('the folder question: $name', (tester) async {
      final stage = _nothingSent();
      await _draw(
        tester,
        const UploadsPage(),
        opened: const OpenUploads(),
        page: 'folder_sheet',
        name: name,
        overrides: stage.overrides,
        prepare: () async {
          await stage.change(
            tester,
            stage.adding,
            addingState(
              question: FolderQuestion(
                foundText: '7 audio files (164 MB) in\u00a0New Music',
                leftOutLines: const [
                  (
                    text:
                        "1 folder couldn't be read in full, so not all of its "
                        'files are included.',
                    isProblem: true,
                  ),
                  (text: '3 other files ignored', isProblem: false),
                ],
                anotherFolderText: another,
              ),
            ),
          );
          await tester.pumpAndSettle();
        },
        expectDrawn: (_) => expect(find.byType(Sheet), findsOneWidget),
      );
    });
  }
}

void _panelTests() {
  for (final (name, shown, said) in <(String, UploadsStage Function(), String)>[
    (
      'reading',
      () => _nothingSent(
        adding: addingState(
          folderReadText: 'Looking for audio files in New Music: 30 found',
        ),
      ),
      'Looking for audio files',
    ),
    (
      'limit',
      () => _nothingSent(
        runs: runsState(null, [
          runEntry(
            'run',
            statusText: 'Not uploaded, over your storage limit: 3 files',
            limitText: storageLimitFileText,
            offersDismiss: true,
          ),
        ]),
        storage: _storage,
      ),
      'over your storage limit',
    ),
    (
      'no_limit',
      () => UploadsStage(
        state: uploadsState(
          isUploading: true,
          storage: const UploadStorageState(
            libraryText: '49.99 GB',
            usedFraction: null,
            batchText: null,
            roomLeftText: null,
          ),
        ),
        runs: runsState(null, [_run]),
      ),
      '49.99 GB',
    ),
  ]) {
    testWidgets('a panel: $name', (tester) async {
      await _draw(
        tester,
        const UploadsPage(),
        opened: const OpenUploads(),
        page: 'uploads',
        name: name,
        overrides: shown().overrides,
        // The card stands below the rows of a compact page.
        prepare: name == 'no_limit'
            ? () async {
                if (tester.view.physicalSize.width >= 1280) return;
                await tester.drag(
                  find.byType(Scrollable).first,
                  const Offset(0, -900),
                );
                await tester.pump();
              }
            : null,
        expectDrawn: (_) => expect(linesWith(tester, said), greaterThan(0)),
      );
    });
  }
}

UploadChildEntry _file(
  String name,
  UploadItemState state, {
  String? errorCode,
  bool needsAttention = false,
}) => childEntry(
  name,
  state: state,
  statusText: uploadStatusText(state, errorCode: errorCode),
  detailText: uploadDetailText(state, errorCode: errorCode, fromArchive: true),
  needsAttention: needsAttention,
  offersReview: state == .reviewReady,
);

const _filesLine =
    '7 files · 1 imported · 1 skipped (already in your library) · '
    '1 needs review · 1 failed · 2 waiting to be checked · 1 importing';

final _files = [
  _file('Still Air.flac', .validating),
  _file('Open Light.flac', .validating),
  _file('Lantern Bus.flac', .committing),
  _file('Late Rain.mp3', .reviewReady),
  _file(
    'Winter Gate.flac',
    .failed,
    errorCode: 'storage_limit_exceeded',
    needsAttention: true,
  ),
  _file('Low Hour.flac', .imported),
  _file('Copper Sky.flac', .duplicate),
];

void _childrenTests() {
  const failed = ErrorStatus(
    message: "Couldn't load the files in this archive.",
    canRetry: true,
  );
  for (final (name, state, said) in [
    (
      'files',
      childrenState(files: _files, countsText: _filesLine),
      'Late Rain.mp3',
    ),
    ('loading', childrenState(status: const LoadingStatus()), 'Loading'),
    ('failed', childrenState(status: failed), "Couldn't load the files"),
    (
      'gone',
      childrenState(
        status: const ErrorStatus(
          message: archiveFileListGoneText,
          canRetry: false,
        ),
      ),
      'no longer',
    ),
    (
      'next_page_failed',
      childrenState(
        files: _files.take(3).toList(),
        nextPage: const ErrorStatus(
          message: "Couldn't load more files.",
          canRetry: true,
        ),
      ),
      "Couldn't load more files.",
    ),
  ]) {
    testWidgets('the files of an archive: $name', (tester) async {
      await _draw(
        tester,
        const UploadChildrenPage(childrenOpened),
        opened: childrenOpened,
        page: 'upload_children',
        name: name,
        overrides: ChildrenStage(state).overrides,
        expectDrawn: (_) {
          expect(find.textContaining(said), findsWidgets);
          if (name == 'files') {
            expect(find.byType(JobRow), findsAtLeast(5));
          }
        },
      );
    });
  }
}
