import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/downloads_fakes.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../fake_downloads_commands.dart';
import 'changed_downloads_samples.dart';
import 'downloads_page_stage.dart';

/// The row about the downloads that changed on the server, and its sheet.
void main() {
  setUpAll(loadAppFonts);

  _rowTests();
  _longListTests();
  _aboveButtonsTests();
  _sentenceTests();
  _unknownChangeTests();
  _commandTests();
  _offTests();
  _dismissTests();
}

/// Opens the sheet of the page that is shown.
Future<void> _review(WidgetTester tester) async {
  await tester.tap(buttonNamed('Review'));
  await tester.pumpAndSettle();
}

/// Shows the sheet over a page with [changed].
Future<FakeDownloadsCommands> _showSheet(
  WidgetTester tester,
  List<ChangedDownloadRow> changed, {
  double width = 390,
}) async {
  final commands = await showDownloads(
    tester,
    downloadsState(changed: changed),
    width: width,
  );
  await _review(tester);
  return commands;
}

Finder _inSheet(Finder part) =>
    find.descendant(of: find.byType(Sheet), matching: part);

List<String> _titlesInSheet(WidgetTester tester) => [
  for (final row in tester.widgetList<JobRow>(_inSheet(find.byType(JobRow))))
    row.title,
];

void _rowTests() {
  testWidgets('the page says how many downloads changed, and Review opens '
      'their sheet; without one it says nothing', (tester) async {
    for (final (changed, said) in [
      (approvedChanged, '3 downloads changed on the server'),
      ([approvedChanged.first], '1 download changed on the server'),
    ]) {
      await showDownloads(tester, downloadsState(changed: changed), width: 390);
      expect(find.text(said), findsOneWidget);
      expect(find.byType(Sheet), findsNothing);

      await _review(tester);
      expect(_titlesInSheet(tester), [for (final row in changed) row.title]);
    }

    await showDownloads(tester, downloadsState(), width: 390);
    expect(find.textContaining('changed on the server'), findsNothing);
    expect(buttonNamed('Review'), findsNothing);
  });

  testWidgets('the row stands above the lists, also above the message of an '
      'empty page', (tester) async {
    for (final (state, below) in [
      (fullDownloads(), downloadRow('Hollow Season')),
      (downloadsState(changed: approvedChanged), find.text(noDownloadsMessage)),
    ]) {
      await showDownloads(tester, state, width: 390);
      expect(
        tester.getRect(buttonNamed('Review')).bottom,
        lessThanOrEqualTo(tester.getRect(below).top),
      );
    }
  });
}

/// What the sheet says of a download with [quality] and [change], on a compact
/// and on a wide layout.
Future<(String, String)> _sentencesOf(
  WidgetTester tester,
  String? quality,
  TrackChange change,
) async {
  final said = <String>[];
  for (final width in const [390.0, 1280.0]) {
    await _showSheet(tester, [
      changedRow('c9', 'Soft Moon', quality: quality, change: change),
    ], width: width);
    said.add(
      spokenLabels(
        tester,
      ).singleWhere((label) => label.startsWith('Soft Moon, ')).substring(11),
    );
  }
  return (said.first, said.last);
}

void _longListTests() {
  testWidgets('the sheet builds only the rows in view of a long list, and '
      'scrolls to the last one', (tester) async {
    await _showSheet(tester, [
      for (var i = 1; i <= 500; i++) changedRow('c$i', 'Track $i'),
    ]);
    expect(_titlesInSheet(tester).first, 'Track 1');
    expect(_titlesInSheet(tester).length, lessThan(30));

    tester
        .state<ScrollableState>(_inSheet(find.byType(Scrollable)))
        .position
        .jumpTo(1e6);
    await tester.pumpAndSettle();
    expect(
      downloadButton('Track 500', 'Dismiss').hitTestable(),
      findsOneWidget,
    );
    expect(buttonNamed('Dismiss all').hitTestable(), findsOneWidget);
  });
}

void _aboveButtonsTests() {
  for (final (width, room) in const [(390.0, 48.0), (1280.0, 31.0)]) {
    testWidgets('a long list stops clear of the buttons below it, '
        '${width.round()} wide', (tester) async {
      await _showSheet(tester, [
        for (var i = 1; i <= 30; i++) changedRow('c$i', 'Track $i'),
      ], width: width);
      final list = tester.getRect(_inSheet(find.byType(Scrollable)));
      final buttons = [
        for (final name in ['Dismiss all', 'Re-download all'])
          tester.getRect(buttonNamed(name)).top,
      ];
      expect(buttons.reduce(math.min) - list.bottom, closeTo(room, 0.5));
    });
  }
}

void _sentenceTests() {
  testWidgets('the sheet says what changed and what the file here is, and '
      'leaves out what is not known', (tester) async {
    for (final (quality, change, compact, wide) in [
      (
        '192 kbps',
        const TagsOrArtworkChange(),
        'The server changed the tags or artwork. Yours: 192 kbps',
        'Tags or artwork changed. Yours: 192 kbps',
      ),
      (
        null,
        const TagsOrArtworkChange(),
        'The server changed the tags or artwork.',
        'Tags or artwork changed.',
      ),
      (
        'Original',
        audioChange(
          codec: 'FLAC',
          kbps: 900,
          bytes: 30300000,
          serverCodec: 'MP3',
          serverKbps: 320,
        ),
        'The server changed the audio. Yours: FLAC, 900 kbps, 30 MB. '
            'Now: MP3, 320 kbps',
        'Server changed the audio. Yours: FLAC, 900 kbps, 30 MB. '
            'Now: MP3, 320 kbps',
      ),
      (
        '192 kbps',
        audioChange(kbps: 190),
        'The server changed the audio. Yours: AAC, 190 kbps. Now: FLAC',
        'Server changed the audio. Yours: AAC, 190 kbps. Now: FLAC',
      ),
      (
        'Original',
        audioChange(
          codec: 'FLAC',
          bytes: 5184000,
          serverCodec: 'MP3',
          serverKbps: 256,
        ),
        'The server changed the audio. Yours: FLAC, 5.2 MB. '
            'Now: MP3, 256 kbps',
        'Server changed the audio. Yours: FLAC, 5.2 MB. Now: MP3, 256 kbps',
      ),
      (
        null,
        audioChange(),
        'The server changed the audio. Yours: AAC. Now: FLAC',
        'Server changed the audio. Yours: AAC. Now: FLAC',
      ),
    ]) {
      expect(await _sentencesOf(tester, quality, change), (compact, wide));
    }
  });
}

void _unknownChangeTests() {
  testWidgets('of a change that is not known the sheet says only that there is '
      'one, and the quality of the file here', (tester) async {
    for (final (quality, said) in const [
      ('192 kbps', 'The track changed on the server. Yours: 192 kbps'),
      (null, 'The track changed on the server.'),
    ]) {
      expect(await _sentencesOf(tester, quality, const UnknownChange()), (
        said,
        said,
      ));
    }
  });
}

void _commandTests() {
  for (final width in [390.0, 1280.0]) {
    testWidgets('at ${width.round()} px every button of the sheet sends the '
        'command of its own row, or that for all', (tester) async {
      final commands = await _showSheet(tester, approvedChanged, width: width);
      for (final (button, call) in [
        (downloadButton('Second Sky', 'Re-download'), 'redownload changed c5'),
        (downloadButton('Second Sky', 'Dismiss'), 'dismiss changed c5'),
        (downloadButton('Amber Garden', 'Dismiss'), 'dismiss changed c1'),
        (buttonNamed('Re-download all'), 'redownload all changed'),
        (buttonNamed('Dismiss all'), 'dismiss all changed'),
      ]) {
        commands.calls.clear();
        await tester.tap(button);
        await tester.pump();
        expect(commands.calls, [call]);
      }
    });
  }
}

void _offTests() {
  testWidgets('offline the sheet offers no re-download, and still Dismiss', (
    tester,
  ) async {
    final commands = await _showSheet(
      tester,
      fullDownloads(isOffline: true).changed,
    );
    await tester.tap(downloadButton('Soft Moon', 'Re-download'));
    await tester.tap(buttonNamed('Re-download all'));
    expect(commands.calls, isEmpty);

    await tester.tap(downloadButton('Soft Moon', 'Dismiss'));
    expect(commands.calls, ['dismiss changed c9']);
  });

  testWidgets('a changed download whose new download is under way says that it '
      'was asked for and has Re-download turned off', (tester) async {
    final commands = await _showSheet(tester, oddChanged);
    expect(
      spokenLabels(tester),
      contains(
        'Second Sky, New download requested, '
        'The server changed the tags or artwork. Yours: 192 kbps',
      ),
    );
    await tester.tap(downloadButton('Second Sky', 'Re-download'));
    expect(commands.calls, isEmpty);
    expect(downloadButton('Second Sky', 'Dismiss'), findsOneWidget);
    expect(downloadButton('Soft Moon', 'Re-download'), findsOneWidget);
    expect(find.textContaining('New download requested'), findsOneWidget);
  });

  testWidgets('offline a changed download whose new download waits does not '
      'say that it is being downloaded', (tester) async {
    await showDownloads(
      tester,
      downloadsState(
        isOffline: true,
        changed: [
          changedRow(
            'c9',
            'Soft Moon',
            isRedownloading: true,
            offersRedownload: false,
          ),
        ],
      ),
      width: 390,
    );
    await _review(tester);
    expect(
      spokenLabels(tester),
      contains(
        'Soft Moon, New download requested, '
        'The server changed the tags or artwork. Yours: 192 kbps',
      ),
    );
    expect(find.textContaining('Re-downloading'), findsNothing);
  });
}

TrackUI _track(String title) =>
    sampleLibrary.tracks.firstWhere((track) => track.title == title);

void _dismissTests() {
  testWidgets('the open sheet loses what is dismissed, shows a download that '
      'changed since Dismiss all was pressed, and at the end has nothing to '
      'review', (tester) async {
    final downloads = ScenarioDownloads(
      changed: [_track('Second Sky'), _track('Amber Garden')],
    );
    await pumpDownloads(tester, width: 390, overrides: downloads.overrides);
    await tester.pump();
    await _review(tester);

    await tester.tap(downloadButton('Second Sky', 'Dismiss'));
    await tester.pump();
    await tester.pump();
    expect(_titlesInSheet(tester), ['Amber Garden']);

    await tester.tap(buttonNamed('Dismiss all'));
    downloads.change(_track('Soft Moon'));
    await tester.pump();
    await tester.pump();
    expect(_titlesInSheet(tester), ['Soft Moon']);
    expect(find.text('Nothing to review'), findsNothing);

    await tester.tap(buttonNamed('Dismiss all'));
    await tester.pump();
    await tester.pump();
    expect(_titlesInSheet(tester), isEmpty);
    expect(_inSheet(find.text('Nothing to review')), findsOneWidget);
    expect(_inSheet(find.byType(Button)), findsNothing);
    expect(buttonNamed('Review'), findsNothing);
  });

  testWidgets('a button of the sheet keeps the keyboard focus when the row '
      'above it goes', (tester) async {
    final downloads = ScenarioDownloads(
      changed: [_track('Second Sky'), _track('Amber Garden')],
    );
    await pumpDownloads(tester, width: 390, overrides: downloads.overrides);
    await tester.pump();
    await _review(tester);
    final button = downloadButton('Amber Garden', 'Dismiss');
    await focusButton(tester, button);

    await tester.tap(downloadButton('Second Sky', 'Dismiss'));
    await tester.pump();
    await tester.pump();
    expect(_titlesInSheet(tester), ['Amber Garden']);
    expect(focusedIn(button), findsOneWidget);
  });
}
