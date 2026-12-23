import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/approved_places.dart';
import '../design/approved_screens.dart';
import '../design/covered_page_sample.dart' show sampleCover;
import '../design/print_piece.dart';
import 'approved_job_rows.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
}

void _approvedTests() {
  for (final page in approvedJobs) {
    testApprovedPlaces<DrawnJob>(
      (theme) =>
          'the job rows of the ${page.name} page at '
          '${page.screen.width.round()} stand where the approved ones do, '
          '$theme',
      page: 'job_rows_${page.name}',
      screen: page.screen,
      parts: page.jobs,
      placeOf: (job) => atOwnHeight(job.at, job.row),
      expectAsApproved: _expectAsApproved,
      themes: approvedThemes(isApprovedInLight: page.isApprovedInLight),
    );
  }
}

Finder _in(Finder row, Type part) =>
    find.descendant(of: row, matching: find.byType(part));

void _expectAsApproved(WidgetTester tester, Finder shown, DrawnJob job) {
  final row = _in(shown, JobRow);
  final name = job.title;
  final place = tester.getRect(row);
  expect(
    place,
    rectMoreOrLessEquals(job.at, epsilon: approvedLetterTolerance),
    reason: name,
  );

  final typed = {
    for (final (:text, :rect) in linesOf(tester, row))
      text: rect.topLeft + place.topLeft,
  };
  expect(typed.keys, unorderedEquals(_textsOf(job)));
  for (final MapEntry(key: line, value: at) in job.lines.entries) {
    expect(typed[line], _near(at), reason: '"$line" of $name');
  }
  for (final (:label, isMain: _, :at) in job.buttons) {
    expect(
      tester.getRect(
        find.descendant(
          of: row,
          matching: find.byWidgetPredicate(
            (part) => part is Button && part.label == label,
          ),
        ),
      ),
      rectMoreOrLessEquals(at, epsilon: approvedLetterTolerance),
      reason: '$label of $name',
    );
  }
  _expectMarks(tester, row, job);
}

/// All that is typed on the row of [job], the names of the buttons in capitals.
List<String> _textsOf(DrawnJob job) => [
  ...job.lines.keys,
  for (final button in job.buttons) button.label.toUpperCase(),
  ?switch (job.status) {
    null => null,
    .running || .skipped => '~',
    .done => '*',
    .incomplete => '!',
    .failed => 'x',
  },
];

/// Checks the cover, the sign and the two lines of [row].
void _expectMarks(WidgetTester tester, Finder row, DrawnJob job) {
  final name = job.title;
  if (job.album == null) {
    expect(_in(row, RawImage), findsNothing);
  } else {
    expect(
      tester.getRect(_in(row, RawImage)),
      rectMoreOrLessEquals(
        job.at.topLeft.translate(2, 2) & const Size.square(40),
        epsilon: 1.5,
      ),
      reason: name,
    );
  }
  if (job.sign case final sign?) {
    expect(tester.getCenter(_in(row, Sign)), _near(sign), reason: name);
  }
  if (job.progressLine case final line?) {
    expect(
      tester.getRect(_in(row, ProgressBar)),
      rectMoreOrLessEquals(line, epsilon: approvedLetterTolerance),
      reason: name,
    );
  } else {
    expect(_in(row, ProgressBar), findsNothing, reason: name);
  }
  if (job.rule case final left?) {
    final rule = tester.getRect(_in(row, Rule));
    expect(rule.centerLeft, _near(left), reason: name);
    expect(rule.right, closeTo(job.at.right, 3), reason: name);
  } else {
    expect(_in(row, Rule), findsNothing, reason: name);
  }
}

Matcher _near(Offset at) =>
    offsetMoreOrLessEquals(at, epsilon: approvedLetterTolerance);

const _states = [
  'waiting',
  'running',
  'running, progress not known',
  'finished, one button',
  'failed, three buttons',
];

void _stateTests() {
  for (final screen in [compact, wide]) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      testWidgets('a job that waits, runs, runs with unknown progress, is over '
          'and has failed fits at both text sizes at ${screen.width.round()}, '
          '$theme', (tester) async {
        final cover = RawImage(image: sampleCover(), fit: BoxFit.fill);
        await captureRenders(
          tester,
          page: 'job_rows_states',
          state: theme,
          widths: [screen.width],
          height: screen.height,
          textScales: const [1, 1.3],
          builder: (_) => osmlApp(
            tokens,
            _Sheet(isWide: screen == wide, rows: _rowsWith(cover)),
          ),
          beforeCapture: (tester) => _expectStatesFit(tester, screen),
        );
      });
    }
  }
}

Future<void> _expectStatesFit(WidgetTester tester, Size screen) async {
  await tester.pump();
  expect(tester.takeException(), isNull);
  for (final (index, state) in _states.indexed) {
    final row = find.byType(JobRow).at(index);
    expect(tester.getRect(row).bottom, lessThan(screen.height));
    expectLinesFit(tester, row, name: 'the row $state');
  }
}

/// [rows] on the ground of a page, as wide as the approved uploads.
class _Sheet extends StatelessWidget {
  const _Sheet({required this.isWide, required this.rows});

  final bool isWide;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, _) => Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: EdgeInsets.fromLTRB(isWide ? 48 : 14, 24, 14, 0),
        child: SizedBox(
          width: isWide ? 732 : 362,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          ),
        ),
      ),
    ),
  );
}

/// A row in each of [_states].
List<JobRow> _rowsWith(Widget cover) => [
  JobRow(
    cover: cover,
    title: 'Lantern Bus.flac',
    details: const ['Waiting', '30 MB'],
    buttons: [_button('Cancel')],
  ),
  JobRow(
    cover: cover,
    title: 'Still Air.flac',
    details: const ['Uploading', '5.3 MB of 18 MB'],
    progress: (part: 0.3),
    buttons: [_button('Cancel')],
  ),
  JobRow(
    cover: cover,
    title: 'Second Sky',
    details: const ['To MP3 320 kbps', '35 MB to about 12 MB'],
    progress: (part: null),
    buttons: [_button('Cancel')],
  ),
  JobRow(
    cover: cover,
    title: 'Low Hour.flac',
    details: const ['Imported', '29 MB'],
    status: .done,
    buttons: [_button('Dismiss')],
  ),
  JobRow(
    cover: cover,
    title: 'Winter Gate.flac',
    details: const [
      'Failed: this would take the library past its storage limit',
    ],
    status: .failed,
    buttons: [
      _button('Try again', kind: .primary),
      _button('Show file'),
      _button('Dismiss'),
    ],
  ),
];

Button _button(String label, {ButtonKind kind = .outlined}) =>
    Button(label: label, kind: kind, size: .low, onTap: () {});
