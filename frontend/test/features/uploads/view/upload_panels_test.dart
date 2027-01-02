import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/progress_bar.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'uploads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _commandTests();
  _cornerTests();
  _sentTests();
  _offTests();
  _limitTests();
  _storageTests();
  _placeTests();
}

const _limit = 'This upload would take your library past its storage limit.';

final _everything = runEntry(
  'run-z',
  name: 'Zulu',
  statusText: 'Choose the folder again to continue',
  failedImports: 2,
  offersReview: true,
  offersChooseFolder: true,
  offersCancel: true,
  offersDismiss: true,
);

const _elsewhere = UploadBatchEntry(
  id: 'batch-a',
  name: 'Alpha',
  tallyText: '3 files · 1 imported',
  failedImports: 1,
  isRetryingImports: false,
  offersReview: true,
);

Finder _button(String spoken) => find.byWidgetPredicate(
  (widget) => widget is Button && widget.spokenLabel == spoken,
  description: 'the button "$spoken"',
);

Finder _bar(String label) => find.byWidgetPredicate(
  (widget) => widget is ProgressBar && widget.label == label,
  description: 'the bar "$label"',
);

Future<void> _press(WidgetTester tester, String spoken) async {
  await tester.ensureVisible(_button(spoken));
  await tester.pump();
  await tester.tap(_button(spoken));
}

void _commandTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px each button of an upload names that '
        'upload', (tester) async {
      final stage = UploadsStage(
        adding: addingState(folderReadText: 'Looking for audio files in Jazz…'),
        runs: runsState(null, [_everything], const [_elsewhere]),
      );
      await stage.show(tester, width: width);
      for (final (spoken, call) in [
        ('Stop reading the folder', 'stop reading'),
        ('Cancel the upload of Zulu', 'cancel run run-z'),
        ('Review tags for Zulu', 'review run run-z'),
        ('Try again for Zulu', 'retry run run-z'),
        ('Choose the folder of Zulu', 'choose folder run-z'),
        ('Dismiss Zulu', 'dismiss run run-z'),
        ('Review tags for Alpha', 'review batch batch-a'),
        ('Try again for Alpha', 'retry batch batch-a'),
      ]) {
        stage.commands.calls.clear();
        await _press(tester, spoken);
        expect(stage.commands.calls, [call], reason: spoken);
      }
    });
  }

  testWidgets('an upload that offers nothing has no button', (tester) async {
    final stage = UploadsStage(
      runs: runsState(null, [runEntry('run', failedImports: 0)]),
    );
    await stage.show(tester);
    expect(linesWith(tester, 'New Music'), 1);
    for (final label in ['Stop', 'Review tags for New Music', 'Dismiss']) {
      expect(_button(label), findsNothing, reason: label);
    }
    expect(buttonNamed('Try again (0)'), findsNothing);
  });
}

void _cornerTests() {
  testWidgets('a line that would run under Stop begins below it', (
    tester,
  ) async {
    const read = 'Looking for audio files in New Music: 30 found';
    const long = 'Field recordings from the long winter';
    final stage = UploadsStage(
      adding: addingState(folderReadText: read),
      runs: runsState(null, [runEntry('run', name: long, offersCancel: true)]),
    );
    for (final width in [390.0, 1280.0]) {
      await stage.show(tester, width: width);
      for (final (spoken, line) in [
        ('Stop reading the folder', read),
        ('Cancel the upload of $long', long),
      ]) {
        expect(
          tester.getTopLeft(find.text(line)).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(_button(spoken)).dy),
          reason: '$line at $width',
        );
      }
    }
  });
}

void _sentTests() {
  testWidgets('an upload says how many files are done and ignored, and the '
      'folder being read has no number yet', (tester) async {
    final stage = UploadsStage(
      runs: runsState(null, [
        runEntry(
          'run',
          progress: const UploadRunProgress(done: 4, total: 1200),
          ignoredText: '3 other files ignored',
          tallyText: '1,200 files · 4 imported',
        ),
      ]),
    );
    await stage.show(tester);
    expect(linesWith(tester, 'New Music  ·  1,200 audio files'), 1);
    expect(linesWith(tester, '4 of 1,200 done  ·  3 other files ignored'), 1);
    expect(linesWith(tester, '1,200 files · 4 imported'), 1);
    ProgressBar bar(String label) => tester.widget(_bar(label));
    expect(bar('Uploading New Music').value, closeTo(4 / 1200, 1e-9));

    await stage.change(
      tester,
      stage.runs,
      runsState(null, [runEntry('run', isFolder: false, name: 'Selected')]),
    );
    expect(linesWith(tester, 'FILES Selected'), 1);
    expect(_bar('Uploading Selected'), findsNothing);
    expect(linesWith(tester, 'done'), 0);

    await stage.change(
      tester,
      stage.adding,
      addingState(folderReadText: 'Looking for audio files in Jazz: 30 found'),
    );
    expect(linesWith(tester, 'Looking for audio files in Jazz: 30 found'), 1);
    expect(bar('Reading the folder').value, isNull);
  });
}

void _offTests() {
  testWidgets('without a server Review tags and Try again are off, and Stop '
      'and Dismiss stay on', (tester) async {
    final stage = UploadsStage(
      state: uploadsState(offReason: 'Unavailable while offline'),
      runs: runsState(null, [_everything], const [_elsewhere]),
    );
    await stage.show(tester);
    bool isOn(String spoken) => tester.widget<Button>(_button(spoken)).enabled;
    for (final spoken in [
      'Review tags for Zulu',
      'Try again for Zulu',
      'Review tags for Alpha',
      'Try again for Alpha',
    ]) {
      expect(isOn(spoken), isFalse, reason: spoken);
    }
    expect(isOn('Cancel the upload of Zulu'), isTrue);
    expect(isOn('Dismiss Zulu'), isTrue);
    expect(isOn('Choose the folder of Zulu'), isTrue);

    await stage.change(tester, stage.adding, addingState(isAdding: true));
    expect(isOn('Choose the folder of Zulu'), isFalse);
  });
}

void _limitTests() {
  testWidgets('what is over the limit stands in the panel on a wide page and '
      'below the rows on a compact one', (tester) async {
    final stage = UploadsStage(
      runs: runsState(null, [
        runEntry('run', limitText: _limit, failedImports: 1),
      ]),
    );
    double top(Finder finder) => tester.getTopLeft(finder).dy;
    final limit = find.text(_limit);
    final lastRow = rowOf('Copper Sky.flac');

    await stage.show(tester);
    expect(top(limit), greaterThan(top(lastRow)));
    expect(top(_button('Try again for New Music')), greaterThan(top(limit)));
    expect(top(find.text('New Music')), lessThan(top(rowOf('Still Air.flac'))));

    await stage.show(tester, width: 1280);
    expect(top(limit), lessThan(top(lastRow)));
    expect(tester.getTopLeft(limit).dx, greaterThan(830));
  });
}

void _storageTests() {
  testWidgets('the card of the storage limit leaves out the bar and each line '
      'that is unknown', (tester) async {
    final stage = UploadsStage(
      state: uploadsState(
        storage: const UploadStorageState(
          libraryText: '49.99 GB of 50 GB',
          usedFraction: 0.999,
          batchText: '173 MB',
          roomLeftText: '12 MB',
        ),
      ),
    );
    await stage.show(tester, width: 1280);
    expect(linesWith(tester, 'STORAGE LIMIT'), 1);
    expect(linesWith(tester, '49.99 GB of 50 GB'), 1);
    expect(linesWith(tester, 'This batch'), 1);
    expect(linesWith(tester, '12 MB'), 1);
    expect(tester.widget<ProgressBar>(_bar('Storage used')).value, 0.999);

    await stage.change(
      tester,
      stage.state,
      uploadsState(
        storage: const UploadStorageState(
          libraryText: '40 GB',
          usedFraction: null,
          batchText: null,
          roomLeftText: null,
        ),
      ),
    );
    expect(linesWith(tester, '40 GB'), 1);
    expect(_bar('Storage used'), findsNothing);
    expect(linesWith(tester, 'This batch'), 0);
    expect(linesWith(tester, 'Room left'), 0);

    await stage.change(tester, stage.state, uploadsState());
    expect(linesWith(tester, 'STORAGE LIMIT'), 0);
  });
}

void _placeTests() {
  testWidgets('a list without files does not say so while an upload stands on '
      'the page', (tester) async {
    final stage = UploadsStage(
      state: uploadsState(
        status: const EmptyStatus(message: 'No uploads yet.'),
        counts: const {.all: 0},
      ),
      rows: const [],
      runs: runsState(null, [runEntry('run')]),
    );
    await stage.show(tester);
    expect(linesWith(tester, 'No uploads yet.'), 0);

    await stage.change(
      tester,
      stage.state,
      uploadsState(
        status: const EmptyStatus(message: 'Nothing to review.'),
        filter: .toReview,
      ),
    );
    expect(linesWith(tester, 'Nothing to review.'), 1);

    await stage.change(tester, stage.runs, runsState());
    await stage.change(
      tester,
      stage.state,
      uploadsState(
        status: const EmptyStatus(message: 'No uploads yet.'),
        counts: const {.all: 0},
      ),
    );
    expect(linesWith(tester, 'No uploads yet.'), 1);
  });
}
