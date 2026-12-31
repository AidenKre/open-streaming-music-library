import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show FocusManager, RichText;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/text_field.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/text_fields.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart';
import '../../../ui/design/panel_stage.dart' show compactWindow, wideWindow;
import 'deletion_review_samples.dart';
import 'deletion_review_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _numberTests();
  _trackTests();
  _sightTests();
  _buttonTests();
  _placeTests();
  _consequenceTests();
}

void _consequenceTests() {
  testWidgets(
    'the sheet says which music may stop by the number of tracks that '
    'are left',
    (tester) async {
      final several = find.textContaining('Any of these tracks');
      final one = find.textContaining('If this track is playing');
      final stage = DeletionReviewStage(tester, reviewSamples['several']!);
      await stage.open();
      expect(several, findsOne);
      expect(one, findsNothing);

      stage.state = reviewState(tracks: [approvedTracks.first]);
      await tester.pumpAndSettle();
      expect(several, findsNothing);
      expect(one, findsOne);
    },
  );
}

final _field = find.byType(TextField);

Button _button(WidgetTester tester, String label) =>
    tester.widget(buttonNamed(label));

void _numberTests() {
  testWidgets('the number field has the focus, takes digits alone, and Enter '
      'in it deletes nothing', (tester) async {
    final stage = DeletionReviewStage(tester, reviewSamples['several']!);
    await stage.open();
    expect(tester.widget<TextField>(_field).label, 'Type 3 to confirm');
    await typeIn(tester, _field, '3 a.-');
    expect(stage.commands.calls, ['type 3']);

    stage.state = reviewSamples['several_right']!;
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(stage.commands.calls, ['type 3']);
    expect(stage.isShown, isTrue);
  });

  testWidgets('a wrong number is said to be one, and what was typed goes with '
      'the list it was for', (tester) async {
    final stage = DeletionReviewStage(tester, reviewSamples['several_wrong']!);
    await stage.open();
    expect(tester.widget<TextField>(_field).error, 'This review has 3 tracks.');
    expect(
      find.text('This review has 3 tracks.').hitTestable(),
      findsOne,
      reason: 'in sight',
    );
    stage.state = reviewState(tracks: approvedTracks.sublist(1));
    await tester.pumpAndSettle();
    expect(shownIn(tester, _field), isEmpty);
    expect(tester.widget<TextField>(_field).error, isNull);
    expect(find.text('Delete 2 tracks from the server permanently'), findsOne);
  });
}

void _trackTests() {
  testWidgets('a track has a line only for what is known, and its own '
      'buttons', (tester) async {
    final stage = DeletionReviewStage(
      tester,
      reviewState(
        tracks: [
          reviewedTrack(
            'a',
            'Salt Line',
            length: const Duration(minutes: 3, seconds: 21),
            details: const ['MP3, 320 kbps'],
            bytes: 24100000,
          ),
          reviewedTrack(
            'b',
            'Velvet Notes',
            verdict: 'This track changed.',
            isBlocking: true,
            offersRefresh: true,
          ),
        ],
        problem: 'Some tracks changed.',
      ),
    );
    await stage.open(window: wideWindow);
    expect(find.textContaining('3:21'), findsOne);
    expect(find.text('MP3, 320 kbps'), findsOne);
    expect(find.text('24 MB · Ready to delete.'), findsOne);
    expect(find.text('This track changed.'), findsOne);
    expect(find.textContaining(RegExp(r'\b0(:00| B)')), findsNothing);
    expect(find.text('Some tracks changed.'), findsOne);
    expect(_field, findsNothing);

    expect(buttonNamed('Refresh'), findsOne);
    await tester.tap(buttonNamed('Refresh'));
    await tester.tap(buttonNamed('Remove').first);
    expect(stage.commands.calls, ['refresh b', 'remove a']);
  });
}

void _sightTests() {
  testWidgets('why nothing can be deleted is brought into sight below many '
      'tracks, also when it comes later', (tester) async {
    final tracks = [
      for (var n = 0; n < 40; n++) reviewedTrack('t$n', 'Track $n'),
    ];
    final stage = DeletionReviewStage(tester, reviewState(tracks: tracks));
    await stage.open();
    stage.state = reviewState(
      tracks: tracks,
      problem: 'An earlier deletion.',
      asksForNumber: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('An earlier deletion.').hitTestable(), findsOne);
  });
}

void _buttonTests() {
  testWidgets('a review of one track has the focus on Cancel, and Delete '
      'permanently only when it is pressed', (tester) async {
    final stage = DeletionReviewStage(tester, reviewSamples['one']!);
    await stage.open();
    expect(_field, findsNothing);
    expect(_button(tester, 'Cancel').autofocus, isTrue);
    expect(FocusManager.instance.primaryFocus!.context, isNotNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.tap(buttonNamed('Delete permanently'));
    expect(stage.commands.calls, ['cancel', 'delete']);
  });

  testWidgets('the focus comes with the preview: on Cancel for one track, in '
      'the number field for several, also when Cancel had it', (tester) async {
    final stage = DeletionReviewStage(tester, reviewSamples['loading']!);
    await stage.open();
    stage.state = reviewSamples['one']!;
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(stage.commands.calls, ['cancel']);

    for (final before in ['conflict', 'error']) {
      stage.commands.calls.clear();
      for (final name in [before, 'loading', 'several']) {
        stage.state = reviewSamples[name]!;
        await tester.pumpAndSettle();
      }
      tester.testTextInput.enterText('3');
      await tester.pumpAndSettle();
      expect(stage.commands.calls, ['type 3'], reason: 'after $before');
    }
  });

  testWidgets('nothing can be pressed that the state does not allow', (
    tester,
  ) async {
    final stage = DeletionReviewStage(tester, reviewSamples['several']!);
    await stage.open();
    expect(_button(tester, 'Delete permanently').enabled, isFalse);

    stage.state = reviewSamples['sending']!;
    await tester.pumpAndSettle();
    expect(_button(tester, 'Delete permanently').isBusy, isTrue);
    expect(_button(tester, 'Cancel').enabled, isFalse);
    expect(
      tester.widgetList<Button>(buttonNamed('Remove')).map((it) => it.enabled),
      [false, false, false],
    );
    expect(tester.widget<TextField>(_field).enabled, isFalse);
  });

  testWidgets('a review without a preview says why, and offers another one '
      'only where that can help', (tester) async {
    final stage = DeletionReviewStage(tester, reviewSamples['error']!);
    await stage.open();
    expect(
      find.text("Couldn't reach the server. Nothing was deleted."),
      findsOne,
    );
    expect(buttonNamed('Delete permanently'), findsNothing);
    await tester.tap(buttonNamed('Review again'));
    expect(stage.commands.calls, ['review again']);

    stage.state = reviewState(
      status: const ErrorStatus(message: 'Too many.', canRetry: false),
      count: 101,
      tracks: const [],
    );
    await tester.pumpAndSettle();
    expect(find.text('Too many.'), findsOne);
    expect(buttonNamed('Review again'), findsNothing);
    expect(buttonNamed('Delete permanently'), findsNothing);
    expect(buttonNamed('Cancel'), findsOne);
  });
}

void _placeTests() {
  for (final (window, least) in const [
    (compactWindow, 40.0),
    (wideWindow, 28.0),
  ]) {
    testWidgets('between the number field of three tracks and the first button '
        'there is clear room, ${window.width.round()} wide', (tester) async {
      final stage = DeletionReviewStage(tester, reviewSamples['several']!);
      await stage.open(window: window);
      final field = tester.getRect(_field);
      final button = tester.getRect(buttonNamed('Delete permanently'));
      expect(button.top - field.bottom, greaterThanOrEqualTo(least));
    });
  }

  for (final (window, textScale) in const [
    (compactWindow, 1.0),
    (compactWindow, 1.3),
    (wideWindow, 1.0),
  ]) {
    testWidgets('Remove stands on the line of the title, also of a track with '
        'more lines, ${window.width.round()} wide with text at $textScale', (
      tester,
    ) async {
      setTextScale(tester, textScale);
      final tracks = [
        approvedTracks.first,
        reviewedTrack(
          'b',
          'Velvet Notes',
          details: const ['MP3, 320 kbps', 'Quiet Rooms'],
          bytes: 8000000,
        ),
      ];
      final stage = DeletionReviewStage(tester, reviewState(tracks: tracks));
      await stage.open(window: window);
      for (final (index, track) in tracks.indexed) {
        final title = tester.getRect(
          find.textContaining(track.title, findRichText: true),
        );
        final word = tester.getRect(
          find.descendant(
            of: buttonNamed('Remove').at(index),
            matching: find.byType(RichText),
          ),
        );
        expect(
          word.center.dy,
          closeTo(title.center.dy, 1),
          reason: track.title,
        );
      }
    });
  }
}
