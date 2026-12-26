import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/library_actions.dart'
    show nothingPlaysOfflineMessage;
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';
import '../design/print_stage.dart' show useScreen;
import 'play_shuffle_stage.dart';

const _longReason =
    '$nothingPlaysOfflineMessage Download an album, or go online again.';

/// Shows a row, or changes the one that is shown, in at most [room] of a page
/// [width] pixels wide. What it reports is added to [reports].
Future<void> _show(
  WidgetTester tester, {
  PlayShuffleSize size = .album,
  String playLabel = 'Play',
  String shuffleLabel = 'Shuffle',
  bool enabled = true,
  String? disabledBecause,
  bool isBusy = false,
  List<FurtherButton> further = const [],
  List<String>? reports,
  double width = 390,
  double room = 356,
  double textScale = 1,
}) => pumpPiece(
  tester,
  OsmlLayoutBuilder(
    builder: (_, _) => Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: room),
        child: PlayShuffleRow(
          size: size,
          playLabel: playLabel,
          shuffleLabel: shuffleLabel,
          enabled: enabled,
          disabledBecause: disabledBecause,
          isBusy: isBusy,
          further: further,
          onPlay: () => reports?.add('play'),
          onShuffle: () => reports?.add('shuffle'),
        ),
      ),
    ),
  ),
  width: width,
  textScale: textScale,
);

Map<String, Rect> _buttons(WidgetTester tester) => {
  for (final (:name, :rect) in targetsOf(tester, playShuffleRow)) name: rect,
};

/// Presses Shuffle and then Play.
Future<void> _pressBoth(WidgetTester tester) async {
  final corner = tester.getTopLeft(playShuffleRow);
  final buttons = _buttons(tester);
  for (final name in ['button Shuffle', 'button Play']) {
    await tester.tapAt(corner + buttons[name]!.center);
    await tester.pump();
  }
}

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _reasonTests();
  _spokenTests();
  _roomTests();
  _sizeTests();
  _furtherTests();
}

void _pressTests() {
  testWidgets('each button reports its own press once', (tester) async {
    final reports = <String>[];
    await _show(tester, reports: reports);

    await _pressBoth(tester);

    expect(reports, ['shuffle', 'play']);
  });

  testWidgets('a busy row takes no press on either button, is as large as '
      'before, and takes presses again after that', (tester) async {
    final reports = <String>[];
    await _show(tester, reports: reports);
    final size = tester.getSize(playShuffleRow);
    final buttons = _buttons(tester);
    final atRest = await paintingOf(tester);

    await _show(tester, reports: reports, isBusy: true);
    await _pressBoth(tester);
    expect(reports, isEmpty);
    expect(tester.getSize(playShuffleRow), size);
    expect(_buttons(tester), buttons);
    expect('~'.allMatches(typedIn(tester, playShuffleRow)), hasLength(2));

    await _show(tester, reports: reports);
    expect((await paintingOf(tester)).looksLike(atRest), isTrue);
    await _pressBoth(tester);
    expect(reports, ['shuffle', 'play']);
  });

  testWidgets('a row that is off without a reason takes no press and is as '
      'high as one that is on', (tester) async {
    final reports = <String>[];
    await _show(tester, reports: reports);
    final size = tester.getSize(playShuffleRow);

    await _show(tester, reports: reports, enabled: false);
    await _pressBoth(tester);

    expect(reports, isEmpty);
    expect(tester.getSize(playShuffleRow), size);
  });
}

void _reasonTests() {
  testWidgets('a reason alone turns both buttons off, stands below them, and '
      'moves neither', (tester) async {
    expect(
      () =>
          PlayShuffleRow(disabledBecause: '', onPlay: () {}, onShuffle: () {}),
      throwsAssertionError,
    );
    final reports = <String>[];
    await _show(tester, reports: reports);
    final buttons = _buttons(tester);

    await _show(
      tester,
      reports: reports,
      disabledBecause: nothingPlaysOfflineMessage,
    );
    await _pressBoth(tester);
    expect(reports, isEmpty);
    expect(_buttons(tester), buttons);
    final reason = linesOf(
      tester,
      playShuffleRow,
    ).singleWhere((line) => line.text == nothingPlaysOfflineMessage);
    expect(
      reason.rect.top,
      greaterThanOrEqualTo(buttons['button Play']!.bottom),
    );

    await _show(tester, reports: reports);
    expect(typedIn(tester, playShuffleRow), isNot(contains('offline')));
    await _pressBoth(tester);
    expect(reports, ['shuffle', 'play']);
  });

  testWidgets('a long reason goes on in more lines and is not cut', (
    tester,
  ) async {
    await _show(tester, disabledBecause: _longReason, room: 294);

    expect(tester.takeException(), isNull);
    final row = tester.getSize(playShuffleRow);
    final bottom = _buttons(tester)['button Play']!.bottom;
    final lines = [
      for (final line in linesOf(tester, playShuffleRow))
        if (line.rect.top >= bottom) line,
    ];
    expect(lines.length, greaterThan(1));
    expect(lines.map((line) => line.text).join(' '), _longReason);
    for (final (:text, :rect) in lines) {
      expect(rect.right, lessThanOrEqualTo(294.1), reason: text);
      expect(rect.bottom, lessThanOrEqualTo(row.height + 0.1), reason: text);
    }
  });

  testWidgets('the reason grows with the text, up to 130%', (tester) async {
    final widths = <double, double>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      await _show(
        tester,
        disabledBecause: nothingPlaysOfflineMessage,
        textScale: scale,
      );
      widths[scale] = linesOf(tester, playShuffleRow)
          .singleWhere((line) => line.text == nothingPlaysOfflineMessage)
          .rect
          .width;
    }

    expect(widths[1.3], closeTo(widths[1.0]! * 1.3, 2));
    expect(widths[2.0], closeTo(widths[1.3]!, 0.1));
  });
}

void _spokenTests() {
  testWidgets('a screen reader finds Play, then Shuffle, each a button that '
      'says whether it is off, and then the reason', (tester) async {
    Future<void> expectSpoken(List<String> labels, {required bool isOn}) async {
      expect(spokenLabels(tester), labels);
      for (final label in ['Play', 'Shuffle']) {
        expect(
          spokenNode(label),
          isSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: isOn,
            hasTapAction: isOn,
          ),
          reason: label,
        );
      }
    }

    await _show(tester);
    await expectSpoken(['Play', 'Shuffle'], isOn: true);
    await _show(tester, enabled: false);
    await expectSpoken(['Play', 'Shuffle'], isOn: false);
    await _show(tester, isBusy: true);
    await expectSpoken(['Play', 'Shuffle'], isOn: false);
    await _show(tester, disabledBecause: nothingPlaysOfflineMessage);
    await expectSpoken([
      'Play',
      'Shuffle',
      nothingPlaysOfflineMessage,
    ], isOn: false);
  });

  testWidgets('the two are spoken as the caller says and still read PLAY and '
      'SHUFFLE', (tester) async {
    await _show(tester, playLabel: 'Play albums', shuffleLabel: 'Mix albums');

    expect(spokenLabels(tester), ['Play albums', 'Mix albums']);
    expect(typedIn(tester, playShuffleRow), '|>PLAY>x>SHUFFLE');
  });
}

void _roomTests() {
  testWidgets('in less room the buttons are narrower, and Shuffle goes below '
      'Play before a label is broken', (tester) async {
    await _show(tester);
    final widest = _buttons(tester);

    await _show(tester, room: 286);
    _expectWhole(tester, room: 286);
    final beside = _buttons(tester);
    final (play, shuffle) = (beside['button Play']!, beside['button Shuffle']!);
    expect(shuffle.top, play.top);
    expect(shuffle.left, greaterThan(play.right));
    expect(
      play.width + shuffle.width,
      lessThan(widest['button Play']!.width + widest['button Shuffle']!.width),
    );

    await _show(tester, room: 286, textScale: 1.3);
    _expectWhole(tester, room: 286);

    await _show(tester, room: 260, textScale: 1.3);
    _expectWhole(tester, room: 260);
    final tight = _buttons(tester);
    expect(tight['button Shuffle']!.top, tight['button Play']!.top);

    await _show(tester, room: 180, textScale: 1.3);
    _expectWhole(tester, room: 180);
    final below = _buttons(tester);
    expect(
      below['button Shuffle']!.top - below['button Play']!.bottom,
      closeTo(OsmlTokens.dark.space(.sm), 0.1),
    );
  });

  testWidgets('a row that is shown takes the widths of a layout that becomes '
      'wide', (tester) async {
    useScreen(tester, size: const Size(1400, 800), pixelRatio: 1);
    await _show(tester);
    expect(_buttons(tester)['button Play']!.width, closeTo(136, 0.1));

    await _show(tester, width: 1280);
    final buttons = _buttons(tester);
    final (play, shuffle) = (
      buttons['button Play']!,
      buttons['button Shuffle']!,
    );
    expect(play.width, closeTo(132, 0.1));
    expect(shuffle.width, closeTo(150, 0.1));
    expect(shuffle.left - play.right, closeTo(14, 0.1));
  });
}

void _sizeTests() {
  // The page of an artist has 258 pixels for its row beside the docked queue.
  for (final (:width, :room, :shuffle) in const [
    (width: 390.0, room: 356.0, shuffle: 124.0),
    (width: 1280.0, room: 356.0, shuffle: 136.0),
    (width: 1280.0, room: 258.0, shuffle: 136.0),
  ]) {
    testWidgets('the row of an artist has its own widths in $room pixels of a '
        'page of $width', (tester) async {
      useScreen(tester, size: const Size(1400, 800), pixelRatio: 1);
      await _show(tester, size: .artist, width: width, room: room);

      expect(_buttons(tester), {
        'button Play': const Rect.fromLTWH(0, 0, 112, 44),
        'button Shuffle': Rect.fromLTWH(122, 0, shuffle, 44),
      });
    });
  }
}

void _furtherTests() {
  testWidgets('further buttons stand after Shuffle, are narrower together with '
      'it in less room, and go on in a second line before a label is broken', (
    tester,
  ) async {
    useScreen(tester, size: const Size(1400, 800), pixelRatio: 1);
    final reports = <String>[];
    Future<List<Rect>> placesIn(double room) async {
      await _show(
        tester,
        width: 1280,
        room: room,
        reports: reports,
        further: [
          for (final (label, width) in [('Play next', 120.0), ('Add', 100.0)])
            (
              width: width,
              button: Button(label: label, onTap: () => reports.add(label)),
            ),
        ],
      );
      _expectWhole(tester, room: room);
      expect(
        linesOf(tester, playShuffleRow).map((line) => line.text),
        containsAll(['PLAY NEXT', 'ADD']),
      );
      final buttons = _buttons(tester);
      expect(buttons.keys, [
        'button Play',
        'button Shuffle',
        'button Play next',
        'button Add',
      ]);
      return [...buttons.values];
    }

    // Play and Shuffle are the wide ones only where all have the room.
    expect(
      [for (final place in await placesIn(544)) place.width],
      [132, 150, 120, 100],
    );
    expect(
      [for (final place in await placesIn(540)) place.width],
      [104, 128, 120, 100],
    );

    final narrower = await placesIn(440);
    expect({for (final place in narrower) place.top}, {0});
    expect(narrower[2].width, lessThan(120));
    expect(narrower.last.right, closeTo(440, 0.1));

    final [play, shuffle, playNext, add] = await placesIn(300);
    expect(shuffle.top, play.top);
    expect(playNext.topLeft, Offset(0, play.bottom + 8));
    expect(add.top, playNext.top);
    await tester.tap(find.text('ADD'));
    expect(reports, ['Add']);
  });
}

/// Checks that the row keeps to its [room] and breaks neither label.
void _expectWhole(WidgetTester tester, {required double room}) {
  expect(tester.takeException(), isNull);
  expect(
    linesOf(tester, playShuffleRow).map((line) => line.text),
    containsAll(['PLAY', 'SHUFFLE']),
  );
  for (final MapEntry(key: name, value: rect) in _buttons(tester).entries) {
    expect(rect.left, greaterThanOrEqualTo(0), reason: name);
    expect(rect.right, lessThanOrEqualTo(room + 0.1), reason: name);
  }
}
