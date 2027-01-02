import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/uploads_notice.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/shimmer.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../downloads/view/downloads_page_stage.dart'
    show focusButton, focusedIn;
import 'uploads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _commandTests();
  _keepOpenTests();
  _reasonTests();
  _filterTests();
  _rowTests();
  _placeTests();
  _endTests();
  _progressTests();
  _visibilityTests();
  _hiddenPageTests();
}

void _commandTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px every control sends its own command, '
        'once', (tester) async {
      final stage = UploadsStage(
        notice: UploadsNotice('2 files were left out'),
      );
      await stage.show(tester, width: width);
      for (final (control, call) in [
        (buttonNamed('Add files'), 'add files'),
        (buttonNamed('Add folder'), 'add folder'),
        (buttonNamed('To review 1'), 'show toReview'),
        (
          find.bySemanticsLabel('Import without review'),
          'import without review: true',
        ),
        (
          find.bySemanticsLabel('Dismiss 2 files were left out'),
          'dismiss the notice',
        ),
        (buttonOf('Open Light.flac', 'Cancel'), 'cancel id of Open Light.flac'),
        (
          buttonOf('Late Rain.mp3', 'Review tags'),
          'reviewTags id of Late Rain.mp3',
        ),
        (
          buttonOf('Copper Sky.flac', 'Upload anyway'),
          'uploadAnyway id of Copper Sky.flac',
        ),
      ]) {
        stage.commands.calls.clear();
        await tester.tap(control);
        await tester.pump();
        expect(stage.commands.calls, [call]);
      }
    });
  }
}

void _keepOpenTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px the page says to keep the app open as '
        'long as files upload', (tester) async {
      const line = 'Keep the app open while files upload.';
      final stage = UploadsStage(state: uploadsState());
      await stage.show(tester, width: width);
      expect(uploadsText(tester), isNot(contains(line)));

      await stage.change(tester, stage.state, uploadsState(isUploading: true));
      expect(uploadsText(tester), contains(line));

      await stage.change(tester, stage.state, uploadsState());
      expect(uploadsText(tester), isNot(contains(line)));
    });
  }
}

void _reasonTests() {
  testWidgets('without the server the buttons are off and the page says why, '
      'once', (tester) async {
    final stage = UploadsStage(
      state: uploadsState(offReason: 'Unavailable while offline'),
      adding: addingState(canAdd: false),
    );
    await stage.show(tester);
    expect(uploadButton(tester, 'Add files').enabled, isFalse);
    expect(uploadButton(tester, 'Add folder').enabled, isFalse);
    expect(linesWith(tester, 'Unavailable while offline'), 1);
  });

  testWidgets('where no folder can be picked Add folder is off and says why, '
      'and Add files is on', (tester) async {
    final stage = UploadsStage(adding: addingState(offersAddFolder: false));
    await stage.show(tester);
    expect(uploadButton(tester, 'Add files').enabled, isTrue);
    expect(uploadButton(tester, 'Add folder').enabled, isFalse);
    expect(
      uploadsText(tester),
      contains('Folders can only be added in the app on a computer.'),
    );

    await stage.change(tester, stage.adding, addingState());
    expect(uploadButton(tester, 'Add folder').enabled, isTrue);
    expect(uploadsText(tester), isNot(contains('Folders can only')));
  });

  testWidgets('a busy server is told while uploads go on', (tester) async {
    const lines = [
      '3 files waiting to be checked',
      'The server is busy. Checking is slower until it is quieter.',
    ];
    await UploadsStage(state: uploadsState(checkLines: lines)).show(tester);
    for (final line in lines) {
      expect(uploadsText(tester), contains(line));
    }
    expect(uploadButton(tester, 'Add files').enabled, isTrue);
  });

  testWidgets('while files are added neither button takes a press', (
    tester,
  ) async {
    final stage = UploadsStage(
      adding: addingState(canAdd: false, isAdding: true),
    );
    await stage.show(tester);
    expect(uploadButton(tester, 'Add files').isBusy, isTrue);
    await tester.tap(buttonNamed('Add files'));
    await tester.tap(buttonNamed('Add folder'));
    expect(stage.commands.calls, isEmpty);
  });
}

void _filterTests() {
  testWidgets('the chips name their list with its number, and a screen reader '
      'hears which one is chosen', (tester) async {
    await UploadsStage(
      state: uploadsState(filter: .toReview),
      rows: [reviewRow],
    ).show(tester);
    for (final (label, isChosen) in const [
      ('All 7', false),
      ('Uploading 2', false),
      ('Waiting 1', false),
      ('To review 1', true),
      ('Failed 1', false),
      ('Done 2', false),
    ]) {
      expect(
        tester
            .getSemantics(buttonNamed(label))
            .getSemanticsData()
            .flagsCollection
            .isSelected
            .toBoolOrNull(),
        isChosen,
        reason: label,
      );
      expect(
        uploadButton(tester, label).kind,
        isChosen ? ButtonKind.primary : ButtonKind.outlined,
        reason: label,
      );
    }
    expect(find.byType(JobRow), findsOneWidget);
  });

  testWidgets('without any upload there are no chips', (tester) async {
    final stage = UploadsStage(state: emptyUploads);
    await stage.show(tester);
    expect(buttonNamed('All 0'), findsNothing);
    expect(uploadsText(tester), contains('No uploads yet.'));

    await stage.change(
      tester,
      stage.state,
      uploadsState(
        status: emptyUploads.status,
        filter: .failed,
        counts: const {UploadFilter.all: 3, UploadFilter.failed: 0},
      ),
    );
    expect(buttonNamed('Failed 0'), findsOneWidget);
  });
}

void _rowTests() {
  testWidgets('a button of a row that needs the server is off without it', (
    tester,
  ) async {
    final stage = UploadsStage(
      state: uploadsState(counts: const {.all: 1}),
      rows: [uploadRow('Late Rain.mp3', .reviewReady, availability: .offline)],
    );
    await stage.show(tester);
    await tester.tap(buttonNamed('Review tags'));
    expect(stage.commands.calls, isEmpty);
    expect(uploadButton(tester, 'Review tags').enabled, isFalse);
  });

  testWidgets('a screen reader hears the file with each button, and how each '
      'file stands', (tester) async {
    await UploadsStage().show(tester);
    final spoken = spokenLabels(tester);
    expect(
      spoken,
      containsAll([
        'Cancel Still Air.flac',
        'Review tags for Late Rain.mp3',
        'Show Winter Gate.flac in its folder',
        'Dismiss Low Hour.flac',
        'Upload Copper Sky.flac anyway',
      ]),
    );
    for (final (name, status) in const [
      ('Lantern Bus.flac', null),
      ('Late Rain.mp3', JobStatus.done),
      ('Winter Gate.flac', JobStatus.failed),
      ('Low Hour.flac', JobStatus.done),
      ('Copper Sky.flac', JobStatus.skipped),
    ]) {
      expect(tester.widget<JobRow>(rowOf(name)).status, status, reason: name);
    }
  });

  testWidgets('a screen reader does not hear that a file is done while it '
      'waits for the review', (tester) async {
    await UploadsStage().show(tester);
    final spoken = spokenLabels(tester);
    expect(spoken, contains('Late Rain.mp3, Ready for review, 5.4 MB'));
    expect(spoken, contains('Low Hour.flac, Done, Imported, 29 MB'));
  });

  testWidgets('a file that the server refuses to import has not the sign of '
      'one that is done', (tester) async {
    await UploadsStage(
      state: uploadsState(counts: const {.all: 1}),
      rows: [
        uploadRow('a.flac', .reviewReady, errorCode: 'upload_library_changed'),
      ],
    ).show(tester);
    expect(tester.widget<JobRow>(rowOf('a.flac')).status, JobStatus.incomplete);
  });

  testWidgets('a file that takes the place of another does not get the focus '
      'of its button', (tester) async {
    final stage = UploadsStage(
      state: uploadsState(counts: const {.all: 2}),
      rows: [waitingRow('a.flac'), waitingRow('b.flac')],
    );
    await stage.show(tester);
    await focusButton(tester, buttonOf('a.flac', 'Cancel'));

    await stage.change(tester, stage.rows, [
      waitingRow('b.flac'),
      waitingRow('c.flac'),
    ]);
    await tester.pump();
    expect(focusedIn(rowOf('b.flac')), findsNothing);
  });
}

void _placeTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px a row that is not loaded yet keeps its '
        'place among the others', (tester) async {
      final stage = UploadsStage(
        state: uploadsState(counts: const {.all: 3}),
        rows: [
          waitingRow('a.flac'),
          const UploadRowLoading(),
          waitingRow('c.flac'),
        ],
      );
      await stage.show(tester, width: width);
      expect(find.byType(RowShimmer), findsOneWidget);
      final below = tester.getRect(rowOf('c.flac'));

      await stage.change(tester, stage.rows, [
        waitingRow('a.flac'),
        waitingRow('b.flac'),
        waitingRow('c.flac'),
      ]);
      expect(
        tester.getRect(rowOf('c.flac')),
        rectMoreOrLessEquals(below, epsilon: 0.1),
      );
      expect(find.byType(RowShimmer), findsNothing);
    });
  }

  testWidgets('rows that could not be read say so once, and can be read '
      'again', (tester) async {
    const text = "Couldn't read these uploads.";
    final stage = UploadsStage(
      state: uploadsState(counts: const {.all: 4}),
      rows: [
        waitingRow('a.flac'),
        const UploadRowUnreadable(),
        const UploadRowUnreadable(),
        const UploadRowUnreadable(),
      ],
    );
    await stage.show(tester);
    expect(linesWith(tester, text), 1);
    await tester.tap(buttonNamed('Try again'));
    expect(stage.commands.calls, ['try again']);

    await stage.change(tester, stage.state, unreadableUploads);
    stage.commands.calls.clear();
    await tester.tap(buttonNamed('Try again'));
    expect(stage.commands.calls, ['try again']);
  });
}

void _endTests() {
  testWidgets('the list ends at a row that could not be read, and goes on once '
      'it can be', (tester) async {
    final stage = UploadsStage(
      state: uploadsState(counts: const {.all: 1000}),
      rows: List.filled(1000, const UploadRowUnreadable()),
    );
    await stage.show(tester);
    await tester.pump();
    ScrollPosition list() =>
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(stage.placesRead.length, lessThan(100));
    expect(list().maxScrollExtent, 0);

    await stage.change(
      tester,
      stage.rows,
      List.filled(1000, const UploadRowLoading()),
    );
    await tester.pump();
    expect(list().maxScrollExtent, greaterThan(0));
  });
}

void _progressTests() {
  testWidgets('what is sent of one file rebuilds only its row', (tester) async {
    final stage = UploadsStage();
    await stage.show(tester);
    List<Object> others() => [
      tester.widget(find.byType(PageTemplate)),
      tester.widget(rowOf('Open Light.flac')),
      tester.widget(rowOf('Lantern Bus.flac')),
      tester.widget(rowOf('Late Rain.mp3')),
    ];
    JobRow sending() => tester.widget(rowOf('Still Air.flac'));
    final before = others();
    expect(sending().progress, (part: 0.3));

    await stage.change(tester, stage.sent, const {
      'Still Air.flac': UploadSent(sizeText: '9 MB of 18 MB', fraction: 0.5),
      'Open Light.flac': UploadSent(sizeText: '19 MB of 24 MB', fraction: 0.78),
    });
    expect(sending().progress, (part: 0.5));
    expect(sending().details, ['Uploading', '9 MB of 18 MB']);
    for (final (at, widget) in others().indexed) {
      expect(widget, same(before[at]));
    }
  });
}

void _visibilityTests() {
  testWidgets('the state of the uploads is asked for as long as the page is '
      'there', (tester) async {
    final stage = UploadsStage();
    await stage.show(tester);
    expect(stage.commands.visible, hasLength(1));

    await tester.pumpWidget(const SizedBox());
    expect(find.byType(UploadsPage), findsNothing);
    expect(stage.commands.visible, isEmpty);
  });
}

void _hiddenPageTests() {
  testWidgets('a page on a hidden tab or under another page says that it is '
      'not on screen', (tester) async {
    final stage = UploadsStage();
    final isTabShown = ValueNotifier(true);
    addTearDown(isTabShown.dispose);
    final aboveTabs = GlobalKey<NavigatorState>();
    final inTab = GlobalKey<NavigatorState>();
    Route<void> route(Widget page) =>
        PageRouteBuilder(pageBuilder: (_, _, _) => page);
    Widget navigatorOf(GlobalKey<NavigatorState> key, Widget first) =>
        Navigator(key: key, onGenerateRoute: (_) => route(first));
    await stage.show(
      tester,
      page: navigatorOf(
        aboveTabs,
        ValueListenableBuilder(
          valueListenable: isTabShown,
          builder: (_, isShown, _) => Visibility(
            visible: isShown,
            maintainState: true,
            child: navigatorOf(inTab, const UploadsPage()),
          ),
        ),
      ),
    );
    expect(stage.commands.visible, hasLength(1));

    isTabShown.value = false;
    await tester.pump();
    expect(stage.commands.visible, isEmpty);
    isTabShown.value = true;
    await tester.pump();
    expect(stage.commands.visible, hasLength(1));

    for (final navigator in [inTab, aboveTabs]) {
      unawaited(navigator.currentState!.push(route(const SizedBox())));
      await tester.pumpAndSettle();
      expect(stage.commands.visible, isEmpty);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(stage.commands.visible, hasLength(1));
    }
  });
}
