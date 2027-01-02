import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/dialog.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'uploads_every_row.dart';
import 'uploads_page_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _besideQueueTests();
  _everyRowTests();
  _statusTests();
  _offTests();
  _noticeTests();
  _dialogTests();
}

/// Draws the page as [stage] says, as `uploads_<name>_<width>w_1x.png`, and has
/// [expectDrawn] look at each.
Future<void> _draw(
  WidgetTester tester,
  UploadsStage stage, {
  required String name,
  String theme = 'dark',
  List<Size> windows = const [compactWindow, wideWindow],
  bool isOffline = false,
  bool isQueueOpen = false,
  Future<void> Function()? prepare,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  const UploadsPage(),
  page: 'uploads',
  name: name,
  theme: theme,
  windows: windows,
  overrides: stage.overrides,
  isOffline: isOffline,
  isQueueOpen: isQueueOpen,
  prepare: (_) async {
    // As opened from Settings: a wide frame marks that then, and a compact one
    // no tab.
    ProviderScope.containerOf(
        tester.element(find.byType(UploadsPage)),
      ).read(navigationCommandsProvider)
      ..open(const OpenSettings(), tab: .library)
      ..open(const OpenUploads());
    await tester.pump();
    await prepare?.call();
  },
  expectDrawn: expectDrawn,
);

/// The height of the line about keeping the app open, which the approved pages
/// do not have: all below it stands as much lower.
const _compactLine = 16.0;
const _wideLine = 43.5;

const _compactButtons = {
  'All 7': Rect.fromLTWH(14, 220, 69, 44),
  'Uploading 2': Rect.fromLTWH(89, 220, 125.4, 44),
  'Waiting 1': Rect.fromLTWH(220.4, 220, 106.6, 44),
  'To review 1': Rect.fromLTWH(14, 270, 125.4, 44),
  'Failed 1': Rect.fromLTWH(145.4, 270, 97.2, 44),
  'Done 2': Rect.fromLTWH(248.6, 270, 78.4, 44),
  'Add files': Rect.fromLTWH(14, 136, 176, 44),
  'Add folder': Rect.fromLTWH(200, 136, 176, 44),
};

const _wideButtons = {
  'All 7': Rect.fromLTWH(110, 122, 71, 44),
  'Uploading 2': Rect.fromLTWH(193, 122, 127.4, 44),
  'Waiting 1': Rect.fromLTWH(332.4, 122, 108.6, 44),
  'To review 1': Rect.fromLTWH(453, 122, 127.4, 44),
  'Failed 1': Rect.fromLTWH(592.4, 122, 99.2, 44),
  'Done 2': Rect.fromLTWH(703.6, 122, 80.4, 44),
};

Map<String, Rect> _lowered(Map<String, Rect> buttons, double by) => {
  for (final MapEntry(key: name, value: at) in buttons.entries)
    name: at.translate(0, by),
};

void _expectApproved(WidgetTester tester, Size window) {
  if (window == compactWindow) {
    expectButtonsAt(tester, {
      'Back': const Rect.fromLTWH(10, 4, 95.8, 44),
      ..._lowered(_compactButtons, _compactLine),
    });
    expectTextsAt(tester, const {
      '7 files': Offset(18, 108),
      'FILTER': Offset(18, 200 + _compactLine),
      'Import without review': Offset(18, 339 + _compactLine),
      'Off': Offset(338, 340 + _compactLine),
    });
  } else {
    expectButtonsAt(tester, {
      'Back': const Rect.fromLTWH(40, 72, 103.6, 44),
      'Add files': const Rect.fromLTWH(904, 72, 150, 44),
      'Add folder': const Rect.fromLTWH(1066, 72, 150, 44),
      ..._lowered(_wideButtons, _wideLine),
    });
    expectTextsAt(tester, const {
      'FILTER': Offset(42, 139 + _wideLine),
      'Import without review': Offset(52, 203 + _wideLine),
      'Off': Offset(682, 204 + _wideLine),
    });
  }
}

void _approvedTests() {
  for (final theme in ['dark', 'light']) {
    testWidgets('the page stands where the approved pages have it, $theme', (
      tester,
    ) async {
      await _draw(
        tester,
        UploadsStage(),
        name: theme == 'dark' ? 'ready' : 'ready_light',
        theme: theme,
        expectDrawn: (window) {
          _expectApproved(tester, window);
          expect(linesReading(tester, _keepOpen), hasLength(1));
          if (window == wideWindow) {
            expectButtonsAt(tester, const {
              'Cancel Still Air.flac': Rect.fromLTWH(
                693.6,
                246 + _wideLine,
                86.4,
                44,
              ),
            });
          }
        },
      );
    });
  }

  testWidgets('the files under one chip stand as on the approved pages', (
    tester,
  ) async {
    await _draw(
      tester,
      UploadsStage(
        state: uploadsState(filter: .toReview, asksToKeepAppOpen: true),
        rows: [reviewRow],
      ),
      name: 'filtered',
      expectDrawn: (window) {
        _expectApproved(tester, window);
        expect(find.byType(JobRow), findsOneWidget);
      },
    );
  });
}

void _besideQueueTests() {
  testWidgets('beside the docked queue the chips are closer and the rows '
      'narrower', (tester) async {
    await _draw(
      tester,
      UploadsStage(),
      name: 'docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      expectDrawn: (_) {
        expectButtonsAt(
          tester,
          _lowered(const {
            'All 7': Rect.fromLTWH(110, 122, 61, 44),
            'Uploading 2': Rect.fromLTWH(179, 122, 117.4, 44),
            'Waiting 1': Rect.fromLTWH(304.4, 122, 98.6, 44),
            'Cancel Still Air.flac': Rect.fromLTWH(413.6, 246, 86.4, 44),
          }, _wideLine),
        );
        expectTextsAt(tester, const {'Off': Offset(462, 204 + _wideLine)});
      },
    );
  });
}

const _keepOpen = 'Keep the app open while files upload.';

void _everyRowTests() {
  for (final (part, rows) in everyRow.indexed) {
    testWidgets('a file in each state stands with its buttons, part '
        '${part + 1}', (tester) async {
      await _draw(
        tester,
        UploadsStage(
          state: uploadsState(
            counts: {.all: rows.length},
            // Only the first part has files that this device sends.
            asksToKeepAppOpen: part == 0,
          ),
          rows: rows,
        ),
        name: 'every_state_${part + 1}',
        prepare: () => _scrollToEnd(tester),
        expectDrawn: (_) {
          expect({
            for (final row in everyRow.flattened) row.state,
          }, UploadItemState.values.toSet());
          rows.forEach(_expectWithButtons);
        },
      );
    });
  }
}

void _expectWithButtons(UploadRowReady row) {
  final name = find.textContaining(row.name, findRichText: true);
  expect(name.hitTestable(), findsWidgets, reason: row.name);
  for (final UploadRowButton(:action) in row.buttons) {
    final button = buttonOf(row.name, everyLabel[action]!);
    expect(button.hitTestable(), findsOneWidget, reason: row.name);
  }
}

Future<void> _scrollToEnd(WidgetTester tester) async {
  final page = tester.state<ScrollableState>(
    find
        .descendant(
          of: find.byType(UploadsPage),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  page.position.jumpTo(page.position.maxScrollExtent);
  await tester.pump();
}

void _statusTests() {
  for (final (name, state, text) in [
    ('empty', emptyUploads, 'No uploads yet.'),
    ('loading', loadingUploads, 'Loading…'),
    (
      'not_read',
      unreadableUploads,
      "Couldn't read the list of uploads on this device.",
    ),
  ]) {
    testWidgets('the page with a list that is "$name" says so', (tester) async {
      await _draw(
        tester,
        UploadsStage(
          state: state,
          // Nothing can be added before the uploads are read.
          adding: addingState(canAdd: state.rowCount != null),
        ),
        name: name,
        expectDrawn: (_) {
          expect(uploadsText(tester), contains(text));
          expect(find.byType(JobRow), findsNothing);
        },
      );
    });
  }
}

void _offTests() {
  testWidgets('offline the page says why its buttons are off', (tester) async {
    await _draw(
      tester,
      UploadsStage(
        state: uploadsState(
          offReason: 'Unavailable while offline',
          asksToKeepAppOpen: true,
        ),
        adding: addingState(canAdd: false),
        rows: approvedRowsWhen(.offline),
      ),
      name: 'offline',
      isOffline: true,
      expectDrawn: (_) {
        expect(linesWith(tester, 'Unavailable while offline'), 1);
        expect(uploadButton(tester, 'Review tags').enabled, isFalse);
      },
    );
  });

  testWidgets('the review deadline, the files to check, a busy server and a '
      'device without folders say so', (tester) async {
    const busy =
        'The server is busy. Files are checked and imported when it is '
        'quieter.';
    const deadline = 'The oldest file waiting for review is deleted on 14 Mar.';
    await _draw(
      tester,
      UploadsStage(
        state: uploadsState(
          asksToKeepAppOpen: true,
          waitingLines: const [deadline, '3 files waiting to be checked', busy],
        ),
      ),
      name: 'server_busy',
      expectDrawn: (_) => expect(
        uploadsText(tester),
        allOf(contains(deadline), contains(busy)),
      ),
    );
    await _draw(
      tester,
      UploadsStage(adding: addingState(offersAddFolder: false)),
      name: 'no_folders',
      windows: const [compactWindow],
      expectDrawn: (_) => expect(
        uploadsText(tester),
        contains('Folders can only be added in the app on a computer.'),
      ),
    );
  });
}

void _noticeTests() {
  testWidgets('a notice names the files that were left out', (tester) async {
    await _draw(
      tester,
      UploadsStage(
        notice: UploadsNotice('2 files were left out', const [
          "North Pier.flac: The file couldn't be read.",
          'Slow Tide.flac: The file is empty.',
        ]),
      ),
      name: 'left_out',
      expectDrawn: (_) {
        expect(uploadsText(tester), contains('North Pier.flac: '));
        expect(uploadsText(tester), contains('Slow Tide.flac: '));
      },
    );
  });
}

void _dialogTests() {
  testWidgets('the question whether to cancel an upload stands over the page', (
    tester,
  ) async {
    final stage = UploadsStage();
    await _draw(
      tester,
      stage,
      name: 'cancel',
      prepare: () async {
        await stage.change(
          tester,
          stage.runs,
          runsState(
            const CancelRunQuestion(
              title: 'Cancel this upload?',
              text:
                  '3 files that are queued or uploading will be cancelled. '
                  '4 files are kept.',
              confirmLabel: 'Cancel upload',
              closeLabel: 'Keep uploading',
            ),
          ),
        );
        // In the second window the question opens one frame later, and its
        // motion starts with the frame after that.
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump(const Duration(seconds: 1));
      },
      expectDrawn: (_) {
        expect(find.byType(Dialog), findsOneWidget);
        final fades = tester.widgetList<FadeTransition>(
          find.ancestor(
            of: find.byType(Dialog),
            matching: find.byType(FadeTransition),
          ),
        );
        expect(fades, isNotEmpty);
        expect(fades.map((fade) => fade.opacity.value), everyElement(1));
      },
    );
  });
}
