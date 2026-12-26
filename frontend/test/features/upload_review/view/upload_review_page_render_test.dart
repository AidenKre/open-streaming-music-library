import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/upload_review/upload_review.dart';
import 'package:frontend/features/upload_review/upload_review_viewmodel.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/duplicate_check_fixtures.dart';
import '../../../helpers/run_async_until.dart';
import '../../../ui/common/approved_tag_forms.dart';
import '../../../ui/common/tag_form_stage.dart' show fieldLabelled;
import '../../../ui/design/approved_cover_pictures.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../../../ui/shell/sample_app_frame.dart';
import 'upload_review_page_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _dockedTests();
  _pictureTests();
  _statusTests();
  _duplicateStateTests();
  _actionStateTests();
}

/// Draws the page in [state] at each of [windows], with the picture of the file
/// once it is printed, as `upload_review_<name>_<width>w_1x.png`.
Future<void> _draw(
  WidgetTester tester,
  UploadReviewState state, {
  required String name,
  List<Size> windows = const [compactWindow],
  PreviewState playing = const PreviewState(),
  bool hasBell = true,
  bool isQueueOpen = false,
  Future<void> Function(Size window)? prepare,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  reviewPageUnderTest(),
  page: 'upload_review',
  name: name,
  windows: windows,
  overrides: reviewFakes(state, playing: playing),
  hasBell: hasBell,
  isQueueOpen: isQueueOpen,
  prepare: (window) async {
    if (state.picture != null) await _untilPictured(tester);
    await prepare?.call(window);
  },
  expectDrawn: expectDrawn,
);

Future<void> _untilPictured(WidgetTester tester) => runAsyncUntil(
  tester,
  () => tester
      .widgetList<RawImage>(
        find.descendant(
          of: find.byType(ItemCover),
          matching: find.byType(RawImage),
        ),
      )
      .any((shown) => shown.image != null),
  reason: 'the picture of the file',
);

/// The picture of the file of the approved page: that of its album.
Future<UploadPicture> _picture(WidgetTester tester) async {
  final bytes = await tester.runAsync(() async {
    final image = await approvedCoverPicture(7);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  return UploadPicture('u1', bytes!);
}

/// Of the fields that the approved page has, those before the number, which the
/// server gives a longer name.
void _expectFields(WidgetTester tester, Size window) {
  final approved = approvedReviewForms.singleWhere(
    (form) => form.screen == window,
  );
  for (final drawn in approved.fields) {
    final label = drawn.label == 'Track' ? 'Track number' : drawn.label!;
    final rect = tester.getRect(fieldLabelled(label));
    expect(
      rect.bottomRight,
      offsetMoreOrLessEquals(drawn.frame.bottomRight, epsilon: 3),
      reason: label,
    );
    expect(rect.left, closeTo(drawn.frame.left, 3), reason: label);
  }
}

/// Where the panel of the duplicates has its headline.
Offset _headline(WidgetTester tester) =>
    tester.getTopLeft(find.text('This audio is already in your library'));

void _expectCompact(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(10, 4, 95.8, 44),
    'Previous file': Rect.fromLTWH(280, 4, 44, 44),
    'Next file': Rect.fromLTWH(332, 4, 44, 44),
    'Skip edits and import': Rect.fromLTWH(16, 678, 358, 44),
    'Confirm and import': Rect.fromLTWH(16, 730, 358, 44),
  });
  expectTextsAt(tester, const {
    'File 1 of 1 ready for review': Offset(18, 108),
    'Late Rain.mp3': Offset(18, 124),
  });
  expect(
    tester.getRect(find.byType(ItemCover)),
    rectMoreOrLessEquals(const Rect.fromLTWH(22, 174, 84, 84), epsilon: 2),
  );
  expect(_headline(tester).dx, closeTo(52, 2));
  expect(_headline(tester).dy, closeTo(514, 4));
}

void _expectWide(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(40, 72, 103.6, 44),
    'Previous': Rect.fromLTWH(48, 652, 140, 48),
    'Next': Rect.fromLTWH(200, 652, 120, 48),
    'Skip edits and import': Rect.fromLTWH(740, 652, 220, 48),
    'Confirm and import': Rect.fromLTWH(976, 652, 240, 48),
    'Use existing track': Rect.fromLTWH(760, 374, 436, 44),
    'Import as separate track': Rect.fromLTWH(760, 426, 436, 44),
  });
  expectTextsAt(tester, const {
    'File 1 of 1 ready for review  ·  Late Rain.mp3': Offset(48, 143),
  });
  expect(
    tester.getRect(find.byType(ItemCover)),
    rectMoreOrLessEquals(const Rect.fromLTWH(60, 216, 150, 150), epsilon: 2),
  );
  expect(_headline(tester).dx, closeTo(792, 2));
  expect(_headline(tester).dy, closeTo(316, 4));
}

void _approvedTests() {
  testWidgets('the page stands where the approved pages have it', (
    tester,
  ) async {
    final picture = await _picture(tester);
    // Only the wide one of the approved pages has the bell.
    for (final window in [compactWindow, wideWindow]) {
      await _draw(
        tester,
        reviewState(picture: picture),
        name: 'reviewing',
        windows: [window],
        hasBell: window == wideWindow,
        expectDrawn: (window) {
          _expectFields(tester, window);
          window == compactWindow
              ? _expectCompact(tester)
              : _expectWide(tester);
        },
      );
    }
  });
}

void _dockedTests() {
  testWidgets('beside the docked queue the picture is smaller and the fields '
      'and the right column narrower', (tester) async {
    final picture = await _picture(tester);
    await _draw(
      tester,
      reviewState(picture: picture),
      name: 'docked',
      windows: const [wideWindow],
      isQueueOpen: true,
      expectDrawn: (_) {
        expect(tester.getSize(find.byType(ItemCover)), const Size(116, 116));
        final title = tester.getRect(fieldLabelled('Title'));
        expect((title.left, title.width), (188, 252));
        expect(tester.getRect(buttonNamed('Play this file')).left, 460);
        for (final name in [
          'Previous',
          'Next',
          'Skip edits and import',
          'Confirm and import',
        ]) {
          expect(buttonNamed(name).hitTestable(), findsOneWidget, reason: name);
        }
      },
    );
  });
}

/// All that is drawn or can be pressed on the page, each with its place.
List<Rect> _places(WidgetTester tester) {
  final page = find.byType(UploadReviewPage);
  final cover = tester.getRect(find.byType(ItemCover));
  return [
    // What the placeholder writes inside the picture goes with the picture.
    for (final (text: _, :rect) in linesOf(tester, page))
      if (!cover.contains(rect.center)) rect,
    for (final (name: _, :rect) in targetsOf(tester, page)) rect,
    cover,
  ];
}

void _pictureTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('the page does not move when the picture arrives, '
        '${window.width} wide', (tester) async {
      final picture = await _picture(tester);
      var without = <Rect>[];
      await _draw(
        tester,
        reviewState(),
        name: 'no_picture',
        windows: [window],
        expectDrawn: (_) {
          expect(find.byType(CoverPlaceholder), findsOneWidget);
          without = _places(tester);
        },
      );
      await _draw(
        tester,
        reviewState(),
        name: 'arrived',
        windows: [window],
        prepare: (_) async {
          ProviderScope.containerOf(
                tester.element(find.byType(UploadReviewPage)),
              ).read(uploadReviewStateProvider(opened).notifier).state =
              reviewState(picture: picture);
          await tester.pump();
          await _untilPictured(tester);
          await tester.pump();
        },
        expectDrawn: (_) {
          expect(find.byType(CoverPlaceholder), findsNothing);
          expect(_places(tester), without);
        },
      );
    });
  }
}

void _statusTests() {
  for (final (name, state, text) in [
    ('loading', loadingReview, 'Loading…'),
    ('empty', emptyReview, 'Nothing to review right now.'),
    ('error', failedReview, "Couldn't load the files to review."),
  ]) {
    testWidgets('the page in the state $name has no bottom bar', (
      tester,
    ) async {
      await _draw(
        tester,
        state,
        name: name,
        windows: const [compactWindow, wideWindow],
        expectDrawn: (_) {
          expect(find.bySemanticsLabel(text), findsWidgets);
          expect(buttonNamed('Confirm and import'), findsNothing);
          expect(find.byType(TextField), findsNothing);
        },
      );
    });
  }
}

void _duplicateStateTests() {
  final both = bannersOf([
    approvedMatch(),
    stagedMatchJson('x', filename: 'x.flac'),
  ]);
  final sound = bannersOf([
    libraryMatchJson('t-1', kind: 'fingerprint', title: 'Late Rain'),
  ]);
  for (final (name, state, shown) in [
    (
      'both_answers',
      reviewState(file: reviewedFile(duplicates: both, canConfirm: false)),
      ['Use existing track', 'Import as separate track', 'Import both'],
    ),
    (
      'sound_only',
      reviewState(file: reviewedFile(duplicates: sound)),
      ["Don't import"],
    ),
    (
      'after_confirm',
      reviewState(
        file: reviewedFile(
          statusText: 'Needs a decision',
          isEditable: false,
          canAct: false,
          canCancel: true,
          duplicates: bannersOf(const []),
          conflict: conflictOf([approvedMatch()]),
        ),
      ),
      ['Use existing track', 'Back to review'],
    ),
    (
      'last_imported',
      reviewState(
        file: reviewedFile(
          statusText: 'Imported',
          isDone: true,
          isEditable: false,
          trackUuid: 't-1',
        ),
        outcome: const ReviewOutcome(
          text: '“Late Rain.mp3” was imported',
          trackUuid: 't-1',
        ),
      ),
      ['View track'],
    ),
  ]) {
    testWidgets('the page in the state $name', (tester) async {
      final picture = await _picture(tester);
      await _draw(
        tester,
        reviewState(file: state.file, outcome: state.outcome, picture: picture),
        name: name,
        expectDrawn: (_) {
          for (final label in shown) {
            expect(buttonNamed(label), findsOneWidget, reason: label);
          }
        },
      );
    });
  }
}

void _actionStateTests() {
  for (final (name, state, button, isOn, isBelowFold) in [
    (
      'importing',
      reviewState(
        isSending: true,
        file: reviewedFile(
          statusText: 'Importing…',
          isEditable: false,
          isImporting: true,
        ),
      ),
      'Confirm and import',
      false,
      false,
    ),
    ('more_ready', reviewState(hasNewFiles: true), 'Show them', true, false),
    (
      'previewing',
      reviewState(
        preview: const ReviewPreview(
          isPlaying: true,
          isOn: true,
          message: null,
        ),
      ),
      'Pause this file',
      true,
      true,
    ),
    (
      'no_written_tags',
      reviewState(
        tagWriting: const TagWriting(
          isOn: false,
          canChange: false,
          text: "This file type can't take written tags.",
        ),
      ),
      'Confirm and import',
      true,
      false,
    ),
  ]) {
    testWidgets('the page in the state $name', (tester) async {
      final picture = await _picture(tester);
      await _draw(
        tester,
        reviewState(
          file: state.file,
          picture: picture,
          hasNewFiles: state.hasNewFiles,
          isSending: state.isSending,
          preview: state.preview,
          tagWriting: state.tagWriting,
        ),
        name: name,
        // Below the fold of a compact page.
        prepare: isBelowFold
            ? (_) async {
                await tester.ensureVisible(buttonNamed(button));
                await tester.pump();
              }
            : null,
        expectDrawn: (_) =>
            expect(tester.widget<Button>(buttonNamed(button)).enabled, isOn),
      );
    });
  }
}
