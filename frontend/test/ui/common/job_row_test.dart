import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/rule.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../design/buttons.dart';
import '../design/print_piece.dart';

final _shown = find.byType(JobRow);

/// The room of a row on a phone, and of one in a column of a wide page.
const _onCompact = (page: 390.0, row: 362.0);
const _onWide = (page: 1280.0, row: 732.0);

typedef _Room = ({double page, double row});

Future<void> _show(
  WidgetTester tester,
  JobRow row, {
  _Room room = _onCompact,
  double textScale = 1,
  OsmlTokens tokens = OsmlTokens.dark,
}) => pumpPiece(
  tester,
  OsmlLayoutBuilder(
    builder: (_, _) => Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: room.row, child: row),
    ),
  ),
  width: room.page,
  textScale: textScale,
  tokens: tokens,
);

JobRow _upload({
  String title = 'Still Air.flac',
  List<String> details = const ['Uploading', '5.3 MB of 18 MB'],
  JobStatus? status,
  WorkProgress? progress,
  List<Button> buttons = const [],
}) => JobRow(
  cover: Semantics(label: 'Cover', child: const SizedBox.expand()),
  title: title,
  details: details,
  status: status,
  progress: progress,
  buttons: buttons,
);

Button _button(String label, [VoidCallback? onTap]) =>
    Button(label: label, size: .low, onTap: onTap ?? () {});

/// Where the button [label] stands, from the top left corner of the row.
Rect _placeOf(WidgetTester tester, String label) =>
    tester.getRect(buttonNamed(label)).shift(-tester.getTopLeft(_shown));

Rect _lineOf(WidgetTester tester, String text) =>
    linesOf(tester, _shown).singleWhere((line) => line.text == text).rect;

/// The lines that the row types.
List<String> _typed(WidgetTester tester) => [
  for (final line in linesOf(tester, _shown)) line.text,
];

void main() {
  setUpAll(loadAppFonts);

  _progressTests();
  _statusTests();
  _spokenTests();
  _buttonTests();
  _textTests();
}

const _spokenUpload = 'Still Air.flac, Uploading, 5.3 MB of 18 MB';

void _progressTests() {
  testWidgets('unknown progress has a line but no percent, typed or spoken, '
      'while none done is 0%', (tester) async {
    for (final room in [_onCompact, _onWide]) {
      await _show(tester, _upload(progress: (part: 0)), room: room);
      expect(_typed(tester), contains('0%'));
      expect(spokenNode(_spokenUpload).value, '0%');

      await _show(tester, _upload(progress: (part: null)), room: room);
      expect(_typed(tester), everyElement(isNot(contains('%'))));
      expect(
        spokenNode(
          'Still Air.flac, In progress, Uploading, 5.3 MB of 18 MB',
        ).value,
        isEmpty,
      );
      expect(
        tester.widget<ProgressBar>(find.byType(ProgressBar)).value,
        isNull,
      );

      await _show(tester, _upload(), room: room);
      expect(_typed(tester), everyElement(isNot(contains('%'))));
      expect(find.byType(ProgressBar), findsNothing);
    }
  });

  testWidgets('progress past an end is shown and spoken as that end', (
    tester,
  ) async {
    for (final (past, end, percent) in [
      (1.3, 1.0, '100%'),
      (-0.2, 0.0, '0%'),
    ]) {
      await _show(tester, _upload(progress: (part: end)));
      final atEnd = await paintingOf(tester);
      await _show(tester, _upload(progress: (part: past)));

      expect((await paintingOf(tester)).looksLike(atEnd), isTrue);
      expect(_typed(tester), contains(percent));
      expect(spokenNode(_spokenUpload).value, percent);
    }
  });

  testWidgets('progress that falls back is shown and spoken as it is given', (
    tester,
  ) async {
    await _show(tester, _upload(progress: (part: 0.456)));
    final first = await paintingOf(tester);
    expect(_typed(tester), contains('46%'));

    await _show(tester, _upload(progress: (part: 0.8)));
    expect(_typed(tester), contains('80%'));
    expect((await paintingOf(tester)).looksLike(first), isFalse);

    await _show(tester, _upload(progress: (part: 0.456)));
    expect((await paintingOf(tester)).looksLike(first), isTrue);
    expect(spokenNode(_spokenUpload).value, '46%');
  });
}

/// Every ink that a row uses is another full colour on black.
final _inks = OsmlTokens(
  color: (token) => switch (token) {
    .background => const Color(0xFF000000),
    .text => const Color(0xFFFFFFFF),
    .textMuted => const Color(0xFF00FF00),
    .firstInk => const Color(0xFF0000FF),
    .success => const Color(0xFF00FFFF),
    .warning => const Color(0xFFFFFF00),
    .error => const Color(0xFFFF0000),
    _ => const Color(0xFFFF00FF),
  },
);

/// Whether a pixel is of the ink [token] of [_inks], also where a letter covers
/// a part of it only.
InkTest _of(OsmlColor token) {
  final ink = _inks.color(token);
  bool fits(int channel, double full) =>
      full == 1 ? channel > 60 : channel < 20;
  return (red, green, blue) =>
      fits(red, ink.r) && fits(green, ink.g) && fits(blue, ink.b);
}

void _statusTests() {
  for (final status in JobStatus.values) {
    const muted = OsmlColor.textMuted;
    final (sign, ink, word, detailsInk) = switch (status) {
      .running => ('~', OsmlColor.firstInk, 'In progress', muted),
      .done => ('*', OsmlColor.success, 'Done', muted),
      .skipped => ('~', OsmlColor.warning, 'Skipped', muted),
      .incomplete => ('!', OsmlColor.warning, 'Warning', muted),
      .failed => ('x', OsmlColor.error, 'Error', OsmlColor.error),
    };
    testWidgets('the status ${status.name} has its sign and ink, and its word '
        'for a screen reader', (tester) async {
      for (final room in [_onCompact, _onWide]) {
        await _show(
          tester,
          _upload(details: const ['Since noon'], status: status),
          room: room,
          tokens: _inks,
        );
        final painting = await paintingOf(tester);
        for (final (words, wanted) in [
          (sign, ink),
          ('Still Air.flac', OsmlColor.text),
          ('Since noon', detailsInk),
        ]) {
          expect(
            painting.boundsOf(_of(wanted), within: _lineOf(tester, words)),
            isNotNull,
            reason: '"$words" in ${wanted.name}',
          );
        }
        expect(spokenLabels(tester), ['Still Air.flac, $word, Since noon']);
      }
    });
  }

  testWidgets('a job without details keeps its sign on a phone', (
    tester,
  ) async {
    await _show(
      tester,
      _upload(details: const [], status: .failed),
      tokens: _inks,
    );
    final painting = await paintingOf(tester);
    expect(
      painting.boundsOf(
        _of(.error),
        within: Offset.zero & tester.getSize(_shown),
      ),
      isNotNull,
    );
    expect(
      _lineOf(tester, 'x').top,
      greaterThanOrEqualTo(_lineOf(tester, 'Still Air.flac').bottom - 1),
    );
    expectLinesFit(tester, _shown, name: 'the row');
  });
}

void _spokenTests() {
  testWidgets('a screen reader hears a job as one item with its state and '
      'percent, and then each button', (tester) async {
    for (final room in [_onCompact, _onWide]) {
      await _show(
        tester,
        _upload(progress: (part: 0.45), buttons: [_button('Cancel')]),
        room: room,
      );
      expect(spokenLabels(tester), [_spokenUpload, 'Cancel']);
      expect(spokenNode(_spokenUpload).value, '45%');

      await _show(
        tester,
        _upload(
          title: 'Clear Signal',
          details: const ['The conversion failed.'],
          status: .failed,
          buttons: [_button('Try again'), _button('Dismiss')],
        ),
        room: room,
      );
      expect(spokenLabels(tester), [
        'Clear Signal, Error, The conversion failed.',
        'Try again',
        'Dismiss',
      ]);
    }
  });

  testWidgets('a job that runs with unknown progress is spoken as one in '
      'progress, unlike one that waits, and by its status where it has one', (
    tester,
  ) async {
    for (final room in [_onCompact, _onWide]) {
      for (final (progress, status, spoken)
          in <(WorkProgress?, JobStatus?, String)>[
            (null, null, _spokenUpload),
            (
              (part: null),
              null,
              'Still Air.flac, In progress, Uploading, 5.3 MB of 18 MB',
            ),
            (
              (part: null),
              .incomplete,
              'Still Air.flac, Warning, Uploading, 5.3 MB of 18 MB',
            ),
          ]) {
        await _show(
          tester,
          _upload(progress: progress, status: status),
          room: room,
        );
        expect(spokenLabels(tester), [spoken]);
        expect(spokenNode(spoken).value, isEmpty);
      }
    }
  });
}

const _three = ['Try again', 'Show file', 'Dismiss'];

JobRow _failed(List<Button> buttons) => _upload(
  title: 'Winter Gate.flac',
  details: const ['Failed'],
  status: .failed,
  buttons: buttons,
);

void _buttonTests() {
  testWidgets('three buttons stand beside the texts where these keep their '
      'room, and otherwise under them, each reporting its own press', (
    tester,
  ) async {
    final pressed = <String>[];
    final row = _failed([
      for (final label in _three) _button(label, () => pressed.add(label)),
    ]);
    // A press past the edge of the screen reaches nothing.
    tester.view.physicalSize =
        const Size(1400, 600) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);

    await _show(tester, row, room: _onWide);
    final [first, second, third] = [
      for (final label in _three) _placeOf(tester, label),
    ];
    expect(third.right, closeTo(732, 0.1));
    expect(third.left - second.right, closeTo(8, 0.1));
    expect(second.left - first.right, closeTo(8, 0.1));
    expect({first.top, second.top, third.top}, hasLength(1));
    expect(first.top, lessThan(_lineOf(tester, 'Winter Gate.flac').bottom));
    for (final label in _three) {
      await tester.tap(buttonNamed(label));
    }
    expect(pressed, _three);

    // Beside three buttons the texts would have 139 pixels here.
    await _show(tester, row, room: (page: 1280, row: 572));
    final under = [for (final label in _three) _placeOf(tester, label)];
    expect({for (final place in under) place.top}, hasLength(1));
    expect(
      under.first.top,
      greaterThanOrEqualTo(_lineOf(tester, 'Failed').bottom),
    );
    expect(
      under.first.left,
      closeTo(_lineOf(tester, 'Winter Gate.flac').left, 1),
    );
  });

  testWidgets('on a phone three buttons go on in a second line, in their '
      'order', (tester) async {
    await _show(tester, _failed([for (final label in _three) _button(label)]));

    final [first, second, third] = [
      for (final label in _three) _placeOf(tester, label),
    ];
    expect(first.top, greaterThanOrEqualTo(_lineOf(tester, 'Failed').bottom));
    expect(second.top, first.top);
    expect(second.left, greaterThanOrEqualTo(first.right));
    expect(third.top, greaterThanOrEqualTo(first.bottom));
    expect(third.left, closeTo(first.left, 0.1));
    expect(tester.getSize(_shown).height, greaterThanOrEqualTo(third.bottom));
  });

  testWidgets('one button stands beside the texts until it leaves them too '
      'little room', (tester) async {
    for (final (label, textScale, isBeside) in [
      ('Review tags', 1.0, true),
      ('Upload anyway', 1.0, false),
      ('Review tags', 1.3, false),
    ]) {
      await _show(tester, _failed([_button(label)]), textScale: textScale);

      final button = _placeOf(tester, label);
      final details = _lineOf(tester, 'Failed');
      if (isBeside) {
        expect(button.right, closeTo(362, 0.1), reason: label);
        expect(button.top, lessThan(details.top), reason: label);
      } else {
        expect(
          button.top,
          greaterThanOrEqualTo(details.bottom),
          reason: '$label at $textScale',
        );
      }
    }
  });

  testWidgets('a button that is wider than the row is narrowed to it', (
    tester,
  ) async {
    const label = 'Upload this file anyway';
    await _show(
      tester,
      _failed([_button(label)]),
      room: (page: 240, row: 240),
      textScale: 1.3,
    );
    expect(tester.takeException(), isNull);
    final button = _placeOf(tester, label);
    expect(button.right, lessThanOrEqualTo(240.1));
    final row = Offset.zero & tester.getSize(_shown);
    expect(row.expandToInclude(button), row);
    for (final line in ['UPLOAD THIS', 'FILE ANYWAY']) {
      expect(
        button.expandToInclude(_lineOf(tester, line)),
        button,
        reason: '"$line" leaves the button',
      );
    }
  });
}

const _longSentence =
    'The server could not read this file: it is not a FLAC file, or a part of '
    'it was lost on the way. Send it again, or listen to it here first.';
const _longTitle =
    'Symphony No. 5 in C Minor, Op. 67, Recorded Live at the Harbour Hall on '
    'the Last Evening of the Winter Season, Remastered from the First Tapes in '
    '2024.flac';

void _textTests() {
  testWidgets('a sentence that is too long goes on in more lines and is never '
      'cut', (tester) async {
    for (final room in [_onCompact, _onWide]) {
      for (final textScale in [1.0, 1.3]) {
        await _show(
          tester,
          _upload(details: const [_longSentence], buttons: [_button('Retry')]),
          room: room,
          textScale: textScale,
        );
        expect(tester.takeException(), isNull);
        expect(_typed(tester).join(' '), contains(_longSentence));
        expectLinesFit(tester, _shown, name: 'the row');
      }
    }
  });

  testWidgets('the rules under two rows whose titles are equally long are not '
      'broken alike', (tester) async {
    final seeds = <int>{};
    for (final title in ['Deleted  ·  3 tracks', 'Deleted  ·  4 tracks']) {
      await _show(tester, _upload(title: title));
      seeds.add(tester.widget<Rule>(find.byType(Rule)).seed);
    }
    expect(seeds, hasLength(2));
  });

  testWidgets('a title that is too long is cut after two lines and spoken '
      'whole', (tester) async {
    for (final room in [_onCompact, _onWide]) {
      await _show(
        tester,
        _upload(
          title: _longTitle,
          details: const ['Uploading'],
          progress: (part: 0.45),
          buttons: [_button('Cancel')],
        ),
        room: room,
      );

      expect(
        linesOf(tester, _shown).where((line) => _longTitle.contains(line.text)),
        hasLength(2),
      );
      expect(_typed(tester), contains('45%'));
      expectLinesFit(tester, _shown, name: 'the row');
      expect(spokenLabels(tester).first, '$_longTitle, Uploading');
    }
  });

  testWidgets('a row grows with the text up to 130%, and fits in a narrow '
      'place', (tester) async {
    final row = _failed([for (final label in _three) _button(label)]);
    final sizes = <double, Size>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      await _show(tester, row, textScale: scale);
      sizes[scale] = tester.getSize(_shown);
    }
    expect(sizes[1.3]!.height, greaterThan(sizes[1.0]!.height));
    expect(sizes[2.0], sizes[1.3]);

    await _show(tester, row, room: (page: 240, row: 240), textScale: 1.3);
    expect(tester.takeException(), isNull);
    expectLinesFit(tester, _shown, name: 'the narrow row');
    for (final label in _three) {
      expect(_placeOf(tester, label).right, lessThanOrEqualTo(240.1));
    }
  });
}
