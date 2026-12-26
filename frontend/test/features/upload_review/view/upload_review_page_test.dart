import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/upload_review/upload_review.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/ui/common/status_line.dart';
import 'package:frontend/ui/common/tag_form.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/switch.dart';

import '../../../helpers/duplicate_check_fixtures.dart';
import '../../../helpers/fake_clock.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/text_fields.dart';
import '../../../ui/common/tag_form_stage.dart' show fieldLabelled;
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../upload_review_harness.dart';
import 'upload_review_page_stage.dart';

void main() {
  _commandTests();
  _secondFormTests();
  _disabledTests();
  _duplicateTests();
  _messageTests();
  _switchValueTests();
  _dayTests();
}

Future<void> _press(WidgetTester tester, String name) async {
  final button = buttonNamed(name);
  await tester.ensureVisible(button.first);
  await tester.pump();
  await tester.tap(button.first);
  await tester.pump();
}

bool _isOn(WidgetTester tester, String name) =>
    tester.widget<Button>(buttonNamed(name).first).enabled;

void _commandTests() {
  testWidgets('every button sends its command for the file that was drawn', (
    tester,
  ) async {
    final commands = await showReview(
      tester,
      reviewState(
        canGoBack: true,
        canGoOn: true,
        hasNewFiles: true,
        notice: 'Note.',
        outcome: const ReviewOutcome(text: 'Done.', trackUuid: 't-9'),
        syncLine: const ServerRestoredLine(),
        file: reviewedFile(offersTryAgain: true),
      ),
    );
    for (final name in [
      'Previous file',
      'Next file',
      'Confirm and import',
      'Skip edits and import',
      'Cancel this file',
      'Try again',
      'Play this file',
      'View track',
      'Dismiss',
      'Show them',
      'Use existing track',
      'Play existing',
    ]) {
      await _press(tester, name);
    }
    await _press(tester, 'Settings');
    expect(commands.calls, [
      'previous',
      'next',
      'confirm u1 v3',
      'skip u1 v3',
      'cancel u1 v3',
      'try file u1 v3',
      'preview',
      'view t-9',
      'dismiss',
      'show new files',
      'useExistingTrack u1 v3',
      'play t-1',
      'settings',
    ]);
  });

  testWidgets('a wide page moves between the files by the buttons below them', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    final commands = await showReview(
      tester,
      reviewState(canGoBack: true, canGoOn: true, notice: 'Note.'),
      width: 1280,
    );
    // At the margin of the page.
    expect(tester.getTopLeft(find.byType(StatusLine)).dx, 40);
    await _press(tester, 'Previous');
    await _press(tester, 'Next');
    expect(commands.calls, ['previous', 'next']);
    expect(buttonNamed('Previous file'), findsNothing);
  });

  testWidgets('the refresh button reports pressRefresh, and is off when the '
      'state says so', (tester) async {
    final commands = await showReview(tester, reviewState());
    await tester.tap(find.byType(RefreshButton));
    await tester.pump();
    expect(commands.calls, ['refresh']);

    await changeReview(tester, reviewState(canRefresh: false));
    await tester.tap(find.byType(RefreshButton));
    await tester.pump();
    expect(commands.calls, ['refresh']);
    expect(
      tester.widget<RefreshButton>(find.byType(RefreshButton)).enabled,
      isFalse,
    );
  });
}

void _secondFormTests() {
  testWidgets('a field below the drawn ones reports its change, and another '
      'file starts both forms anew at the top', (tester) async {
    final commands = await showReview(tester, reviewState());
    for (final (label, typed) in [('Title', 'Typed'), ('Genre', 'typed')]) {
      await tester.ensureVisible(fieldLabelled(label));
      await tester.pump();
      await tester.tap(fieldLabelled(label));
      await tester.pump();
      await tester.enterText(fieldLabelled(label), typed);
      await tester.pump();
    }
    expect(commands.calls, ['title: Typed', 'genre: typed']);
    final subjects = [
      for (final form in tester.widgetList<TagForm>(find.byType(TagForm)))
        form.subject,
    ];
    expect(subjects, ['u1', 'u1']);

    await changeReview(tester, reviewState(file: reviewedFile(uuid: 'u2')));
    expect(shownIn(tester, fieldLabelled('Genre')), isEmpty);
    expect(shownIn(tester, fieldLabelled('Title')), 'Late Rain');
  });
}

void _disabledTests() {
  testWidgets('while a file is imported the buttons for it are off, the form '
      'is read only and its duplicates stay', (tester) async {
    await showReview(
      tester,
      reviewState(
        isSending: true,
        file: reviewedFile(isEditable: false, isImporting: true),
        preview: const ReviewPreview(
          isPlaying: false,
          isOn: false,
          message: "Preview couldn't play",
        ),
        tagWriting: const TagWriting(isOn: false, canChange: false, text: 'x'),
      ),
    );
    for (final name in [
      'Skip edits and import',
      'Confirm and import',
      'Cancel this file',
      'Use existing track',
      'Play this file',
    ]) {
      expect(_isOn(tester, name), isFalse, reason: name);
    }
    expect(
      tester.widgetList<TagForm>(find.byType(TagForm)).map((f) => f.isReadOnly),
      [true, true],
    );
    expect(find.text("Preview couldn't play"), findsOneWidget);
    expect(find.text('This audio is already in your library'), findsOneWidget);
    // Said once, not by the sign as well.
    expect(
      find.bySemanticsLabel('This audio is already in your library'),
      findsOneWidget,
    );
  });

  testWidgets('a file that needs both answers cannot be confirmed, and can '
      'still be skipped', (tester) async {
    await showReview(
      tester,
      reviewState(file: reviewedFile(canConfirm: false)),
    );
    expect(_isOn(tester, 'Confirm and import'), isFalse);
    expect(_isOn(tester, 'Skip edits and import'), isTrue);
  });

  testWidgets('a file type that takes no tags says so, and its switch takes '
      'no press', (tester) async {
    const text = "This file type can't take written tags.";
    final commands = await showReview(
      tester,
      reviewState(
        tagWriting: const TagWriting(isOn: false, canChange: false, text: text),
      ),
    );
    expect(find.text(text), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).enabled, isFalse);
    await tester.tap(find.byType(Switch), warnIfMissed: false);
    expect(commands.calls, isEmpty);
  });
}

void _duplicateTests() {
  testWidgets('a long list of matches shows five until it is opened, and a '
      'new version of the file folds it again', (tester) async {
    final many = bannersOf([
      for (var n = 8; n > 0; n--) libraryMatchJson('t-$n'),
    ]);
    await showReview(tester, reviewState(file: reviewedFile(duplicates: many)));
    expect(buttonNamed('Play existing'), findsNWidgets(5));
    await _press(tester, '+3 more');
    expect(buttonNamed('Play existing'), findsNWidgets(8));

    await changeReview(
      tester,
      reviewState(file: reviewedFile(version: 4, duplicates: many)),
    );
    expect(buttonNamed('Play existing'), findsNWidgets(5));
  });

  testWidgets('an answered question shows what was chosen, and a match that is '
      'gone has no play button', (tester) async {
    final gone = DuplicateBanners.of(
      reviewItem(
        'u1',
        check: duplicateCheckJson(
          matches: [libraryMatchJson('t-1', available: false)],
        ),
      ),
      chosen: const {DuplicateGroup.library},
    );
    await showReview(tester, reviewState(file: reviewedFile(duplicates: gone)));
    expect(
      find.text('It will be imported as a separate track.'),
      findsOneWidget,
    );
    expect(buttonNamed('Import as separate track'), findsNothing);
    expect(buttonNamed('Play existing'), findsNothing);
  });

  testWidgets('a track that plays offers to pause it, also while the others '
      'cannot be played', (tester) async {
    final commands = await showReview(
      tester,
      reviewState(file: reviewedFile(canPlayTracks: false)),
      playing: const PreviewState(
        source: LibraryTrackPreview('t-1'),
        status: PreviewStatus.playing,
      ),
    );
    await _press(tester, 'Pause existing');
    expect(commands.calls, ['play t-1']);
    expect(buttonNamed('Play existing'), findsNothing);
  });

  testWidgets('a duplicate found after confirm stands alone, with its two '
      'answers', (tester) async {
    final commands = await showReview(
      tester,
      reviewState(
        file: reviewedFile(
          errorText: 'Error of the file.',
          conflict: conflictOf([approvedMatch('t-2')]),
        ),
      ),
    );
    expect(
      find.text('This audio was added to your library after your review'),
      findsOneWidget,
    );
    expect(find.text('This audio is already in your library'), findsNothing);
    expect(find.text('Error of the file.'), findsNothing);
    await _press(tester, 'Back to review');
    expect(commands.calls, ['backToReview u1 v3']);
  });
}

void _messageTests() {
  testWidgets('the file that was imported last has its outcome and no form', (
    tester,
  ) async {
    await showReview(
      tester,
      reviewState(
        file: reviewedFile(isEditable: false, isDone: true, trackUuid: 't-1'),
        outcome: const ReviewOutcome(
          text: '“Late Rain.mp3” was imported',
          trackUuid: 't-1',
        ),
      ),
    );
    expect(find.text('“Late Rain.mp3” was imported'), findsOneWidget);
    expect(buttonNamed('View track'), findsOneWidget);
    expect(find.byType(TagForm), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('This audio is already in your library'), findsNothing);
  });
}

const _switchName = 'Write these tags into the imported file';

void _switchValueTests() {
  for (final turns in [false, true]) {
    testWidgets('the page opens with the switch off, and Confirm writes the '
        'tags only once it is turned on: $turns', (tester) async {
      final h = UploadReviewHarness(files: [file('u1')]);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 2400);
      addTearDown(tester.view.reset);
      await h.opens();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: osmlApp(.dark, UploadReviewPage(opened: h.opened)),
        ),
      );
      await tester.pump();
      final toggle = tester.widget<Switch>(find.byType(Switch));
      expect(
        (toggle.label, toggle.isOn, toggle.enabled),
        (_switchName, false, true),
      );
      expect(find.text('Your original file is never changed.'), findsOneWidget);
      if (turns) {
        await tester.tap(find.byType(Switch));
        await tester.pump();
      }
      await _press(tester, 'Confirm and import');
      expect(h.review.confirmed.single.$4, turns);
      await teardownTree(tester);
      h.container.dispose();
      await tester.pump();
    });
  }
}

void _dayTests() {
  testWidgets('a review that stays open names the day of another upload once '
      'that day is over', (tester) async {
    final sent = DateTime(2026, 11, 9, 14, 2).millisecondsSinceEpoch;
    final h = UploadReviewHarness(
      clock: FakeClock(startUtcMs: sent),
      files: [
        file(
          'u1',
          matches: [
            stagedMatchJson(
              'i-1',
              filename: 'x.flac',
              batchUuid: 'b-0',
              batchCreatedAt: sent ~/ 1000,
            ),
          ],
        ),
      ],
    );
    await h.opens();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: h.container,
        child: osmlApp(.dark, UploadReviewPage(opened: h.opened)),
      ),
    );
    await tester.pump();
    const headline = 'Same audio as x.flac in your upload from';
    expect(find.text('$headline 2:02 PM'), findsOneWidget);

    h.clock.advance(const Duration(days: 3));
    h.commands.changeTag('title', 'New');
    await tester.pump();
    expect(find.text('$headline 9 Nov 2026, 2:02 PM'), findsOneWidget);
    await teardownTree(tester);
    h.container.dispose();
    await tester.pump();
  });
}
