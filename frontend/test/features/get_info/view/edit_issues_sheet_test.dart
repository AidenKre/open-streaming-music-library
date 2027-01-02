import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../ui/design/buttons.dart';
import '../../../ui/design/panel_stage.dart';
import 'edit_issues_samples.dart';
import 'edit_issues_stage.dart';

void main() {
  _questionTests();
  _headingTests();
  _listTests();
  _unsavedTests();
  _emptyTests();
  _openTests();
}

/// The labels of the buttons on the screen, each once.
Set<String?> _buttons(WidgetTester tester) => {
  for (final button in tester.widgetList<Button>(find.byType(Button)))
    button.label,
};

void _questionTests() {
  testWidgets('a conflict that is asked alone has its three answers', (
    tester,
  ) async {
    final stage = EditIssuesStage(tester, issueSamples['conflict']!);
    await stage.open();
    expect(_buttons(tester), {'Decide later', 'Take server', 'Keep mine'});
    for (final label in ['Keep mine', 'Take server', 'Decide later']) {
      await tester.tap(buttonNamed(label));
    }
    expect(stage.commands.calls, ['keep 1', 'take 1', 'later']);
  });

  testWidgets('the conflict of an album lists the tracks that changed', (
    tester,
  ) async {
    final stage = EditIssuesStage(tester, issueSamples['album_conflict']!);
    await stage.open();
    expect(
      find.textContaining('“Salt and Signal” changed on the server'),
      findsOne,
    );
    expect(
      find.text('2 of 11 tracks changed on the server since you edited them:'),
      findsOne,
    );
    expect(find.textContaining('Night Drive'), findsOne);
    expect(find.textContaining('Paper Lanterns'), findsOne);
  });

  testWidgets('a rename that asks to merge says what that does, and its '
      'buttons say what they do', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['merge']!);
    await stage.open();
    expect(find.text(mergeQuestion.question), findsOne);
    expect(
      find.text(
        '2 albums and 1 single move to Mira Velde. The name changes on 8 '
        'tracks, and Mira Velde then has 41. Mira Veld is no longer listed.',
      ),
      findsOne,
    );
    expect(
      find.textContaining(
        '“Salt and Signal” becomes “Salt and Signal (Mira Veld)”.',
      ),
      findsOne,
    );
    expect(find.text("A merge can't be undone."), findsOne);
    expect(find.textContaining('changed on the server'), findsNothing);
    expect(_buttons(tester), {
      'Decide later',
      'Discard rename',
      'Merge artists',
    });
    for (final label in ['Merge artists', 'Discard rename', 'Decide later']) {
      await tester.tap(buttonNamed(label));
    }
    expect(stage.commands.calls, ['merge', 'discard', 'later']);
  });

  testWidgets('a merge that is not read yet cannot be agreed to, and one that '
      'cannot be read can be read again', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['merge_loading']!);
    await stage.open();
    bool canMerge() =>
        tester.widget<Button>(buttonNamed('Merge artists')).enabled;
    expect(canMerge(), isFalse);
    expect(find.text("Couldn't load what the merge changes."), findsNothing);

    await stage.show(issueSamples['merge_unread']!);
    expect(canMerge(), isFalse);
    expect(find.text("Couldn't load what the merge changes."), findsOne);
    await tester.tap(buttonNamed('Try again'));
    await tester.tap(buttonNamed('Discard rename'));
    await tester.tap(buttonNamed('Decide later'));
    expect(stage.commands.calls, ['read merge', 'discard', 'later']);
  });

  testWidgets('where nobody has the name any more, the sheet offers a plain '
      'rename and warns of no merge', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['merge_not_needed']!);
    await stage.open();
    expect(
      find.text(
        'No other artist is called Mira Velde any more, so this rename will '
        'not merge anything.',
      ),
      findsOne,
    );
    expect(find.text(mergeQuestion.question), findsNothing);
    expect(find.text("A merge can't be undone."), findsNothing);
    expect(_buttons(tester), {
      'Decide later',
      'Discard rename',
      'Rename artist',
    });
    await tester.tap(buttonNamed('Rename artist'));
    expect(stage.commands.calls, ['merge']);
  });
}

void _headingTests() {
  testWidgets('the heading speaks of merging until nobody has the name any '
      'more', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['merge_loading']!);
    await stage.open();
    String heading() => tester.widget<Sheet>(find.byType(Sheet)).name;
    expect(heading(), 'Merge two artists?');

    await stage.show(issueSamples['merge_unread']!);
    expect(heading(), 'Merge two artists?');

    await stage.show(issueSamples['merge_not_needed']!);
    expect(heading(), 'Rename this artist?');
    expect(find.text('Merge two artists?'), findsNothing);
  });
}

void _listTests() {
  testWidgets('several edits are listed by why they are there, conflicts '
      'first, each with its own buttons', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['several']!);
    // The whole list is in sight.
    await stage.open(window: const Size(1280, 1600));
    final names = [
      for (final text in [
        'IN CONFLICT',
        'Night Drive',
        'Salt and Signal',
        'Mira Veld',
        'REJECTED',
        'Tidewater',
        'NOT SAVED YET',
        'Glass Harbour',
      ])
        tester.getTopLeft(find.text(text)).dy,
    ];
    expect(names, [...names]..sort());
    expect(find.text('Mira Velde · 11 tracks'), findsOne);
    expect(find.text('8 tracks'), findsOne);
    expect(find.text(rejectedAlbum.reason), findsOne);
    expect(find.text(unsavedTrack.sentence), findsOne);

    for (final button in [
      'Keep mine Night Drive',
      'Take server Salt and Signal',
      'Review Mira Veld',
      'Dismiss Tidewater',
      'Try again Glass Harbour',
    ]) {
      await tester.tap(find.bySemanticsLabel(button));
    }
    await tester.tap(buttonNamed('Decide later'));
    expect(stage.commands.calls, [
      'keep 1',
      'take 2',
      'review 3',
      'dismiss 4',
      'try 5',
      'later',
    ]);
    expect(buttonNamed('Keep mine'), findsNWidgets(2), reason: 'not to merge');
  });
}

void _unsavedTests() {
  testWidgets('Try again is busy while the edit is sent, and off with the '
      'reason while it cannot be', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['sending']!);
    await stage.open();
    Button tryAgain() => tester.widget(buttonNamed('Try again'));
    expect(tryAgain().isBusy, isTrue);

    await stage.show(issueSamples['unsaved_offline']!);
    expect((tryAgain().isBusy, tryAgain().enabled), (false, false));
    expect(find.text('Unavailable while offline'), findsOne);

    await stage.show(issueSamples['unsaved']!);
    expect((tryAgain().isBusy, tryAgain().enabled), (false, true));
    expect(find.text('Unavailable while offline'), findsNothing);
  });
}

void _emptyTests() {
  testWidgets('the sheet stays with the last edit gone and says so, and a '
      'failed read can be tried again', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['conflict']!);
    await stage.open();
    await stage.show(issueSamples['empty']!);
    expect(find.text('Nothing to review'), findsOne);
    expect(_buttons(tester), {'Close'});
    await tester.tap(buttonNamed('Close'));

    await stage.show(issueSamples['error']!);
    expect(find.text("Couldn't load your edits."), findsOne);
    await tester.tap(buttonNamed('Try again'));
    expect(stage.commands.calls, ['close', 'read again']);
  });
}

void _openTests() {
  for (final MapEntry(key: name, value: cancel) in cancels.entries) {
    testWidgets('$name closes the sheet and answers nothing', (tester) async {
      final stage = EditIssuesStage(tester, issueSamples['conflict']!);
      await stage.open();
      expect(stage.isShown, isTrue);
      await cancel(tester);
      await tester.pumpAndSettle();
      expect(stage.isShown, isFalse);
      expect(stage.commands.calls, ['close']);
    });
  }

  testWidgets('the sheet closes with its state', (tester) async {
    final stage = EditIssuesStage(tester, issueSamples['conflict']!);
    await stage.open();
    await stage.show(
      issuesState([trackConflict], asked: trackConflict, isOpen: false),
    );
    expect(stage.isShown, isFalse);
    expect(stage.commands.calls, isEmpty);
  });
}
