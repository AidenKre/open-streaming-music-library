import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/row_action.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/approved_places.dart';
import '../design/approved_screens.dart';
import '../design/buttons.dart';
import '../design/print_piece.dart';
import 'approved_select_bars.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _stateTests();
}

void _approvedTests() {
  for (final drawn in approvedSelectBars) {
    testApprovedPlaces<DrawnSelectBar>(
      (theme) =>
          'the select bar of the ${drawn.page} page at '
          '${drawn.screen.width.round()} stands where the approved one does, '
          '$theme',
      page: 'select_bar_${drawn.page}',
      screen: drawn.screen,
      parts: [drawn],
      placeOf: (drawn) => atOwnHeight(drawn.at, drawn.bar),
      expectAsApproved: _expectAsApproved,
      themes: approvedThemes(isApprovedInLight: false),
    );
  }
}

void _expectAsApproved(
  WidgetTester tester,
  Finder shown,
  DrawnSelectBar drawn,
) {
  final bar = find.descendant(of: shown, matching: find.byType(SelectBar));
  final place = tester.getRect(bar);
  expect(
    place,
    rectMoreOrLessEquals(drawn.at, epsilon: approvedLetterTolerance),
  );

  final typed = {
    for (final (:text, :rect) in linesOf(tester, bar))
      text: rect.topLeft + place.topLeft,
  };
  for (final MapEntry(key: line, value: at) in drawn.lines.entries) {
    expect(typed.keys, contains(line));
    expect(
      typed[line],
      offsetMoreOrLessEquals(at, epsilon: approvedLetterTolerance),
      reason: line,
    );
  }

  expect(
    find.descendant(of: bar, matching: find.byType(Button)),
    findsNWidgets(drawn.buttons.length),
  );
  for (final MapEntry(key: label, value: at) in drawn.buttons.entries) {
    final button = buttonNamed(label);
    expect(
      tester.getRect(button),
      rectMoreOrLessEquals(at, epsilon: approvedLetterTolerance),
      reason: label,
    );
    expect(tester.widget<Button>(button).kind, switch (label) {
      'Cancel' => ButtonKind.quiet,
      'Play' ||
      'Download 3 albums' ||
      'Convert 3 albums…' => ButtonKind.primary,
      'Delete 10 downloads' => ButtonKind.destructive,
      _ => ButtonKind.outlined,
    }, reason: label);
  }
}

/// The bars of a picture, by what each of them shows.
typedef _Sheet = ({String name, Map<String, SelectBar> bars});

void _stateTests() {
  for (final sheet in _sheets) {
    for (final screen in [compact, wide]) {
      for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
        testWidgets('a select bar with ${sheet.bars.keys.join(', ')} fits at '
            'both text sizes at ${screen.width.round()}, $theme', (
          tester,
        ) async {
          await _drawSheet(tester, sheet, screen, (theme, tokens));
        });
      }
    }
  }
}

Future<void> _drawSheet(
  WidgetTester tester,
  _Sheet sheet,
  Size screen,
  (String, OsmlTokens) theme,
) async {
  final (themeName, tokens) = theme;
  await captureRenders(
    tester,
    page: 'select_bars_${sheet.name}',
    state: themeName,
    widths: [screen.width],
    height: screen.height,
    textScales: const [1, 1.3],
    builder: (_) => osmlApp(
      tokens,
      OsmlLayoutBuilder(
        builder: (_, _) => Column(
          spacing: 16,
          children: [const SizedBox.shrink(), ...sheet.bars.values],
        ),
      ),
    ),
    beforeCapture: (tester) async {
      await tester.pump();
      expect(tester.takeException(), isNull);
      for (final (index, state) in sheet.bars.keys.indexed) {
        final bar = find.byType(SelectBar).at(index);
        expect(tester.getRect(bar).bottom, lessThan(screen.height));
        expectLinesFit(tester, bar, name: 'the bar with $state');
      }
    },
  );
}

void _ignore() {}

const _play = RowAction(label: 'Play', sign: .play, onTap: _ignore);
const _playNext = RowAction(label: 'Play next', onTap: _ignore);
const _queue = RowAction(label: 'Queue', sign: .add, onTap: _ignore);

final _sheets = <_Sheet>[
  (
    name: 'counts',
    bars: {
      'none selected': SelectBar(
        count: 0,
        secondLine: 'Albums',
        actions: const [_play, _playNext, _queue],
        exit: .cancel,
        onExit: _ignore,
      ),
      'one selected and one action': SelectBar(
        count: 1,
        secondLine: '4 min  ·  26 MB',
        actions: const [RowAction(label: 'Review deletion', onTap: _ignore)],
        exit: .clear,
        onExit: _ignore,
      ),
      'many selected': SelectBar(
        count: 1204,
        secondLine: 'Tracks',
        actions: const [_play, _playNext, _queue],
        exit: .cancel,
        onExit: _ignore,
      ),
    },
  ),
  (
    name: 'actions',
    bars: {
      'four actions': SelectBar(
        count: 3,
        secondLine: 'Tracks',
        actions: const [
          _play,
          _playNext,
          _queue,
          RowAction(label: 'Download', onTap: _ignore),
        ],
        exit: .cancel,
        onExit: _ignore,
      ),
      'a menu': SelectBar(
        count: 7,
        selectedText: '3 albums + 4 tracks',
        secondLine: '25 tracks in all',
        actions: const [RowAction(label: 'Download 25 tracks', onTap: _ignore)],
        menu: (spokenLabel: 'Quality', onTap: _ignore),
        exit: .cancel,
        onExit: _ignore,
      ),
      'an action on a line of its own': SelectBar(
        count: 3,
        secondLine: 'Albums',
        actions: const [_play, _playNext, _queue],
        destructive: const RowAction(
          label: 'Delete 41 downloads',
          sign: .close,
          onTap: _ignore,
        ),
        exit: .cancel,
        onExit: _ignore,
      ),
    },
  ),
];
