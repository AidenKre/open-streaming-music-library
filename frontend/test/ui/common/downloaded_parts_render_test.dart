import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';
import 'package:frontend/ui/common/downloaded_only_badge.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/focus_ring.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/state_renders.dart';
import '../design/approved_buttons.dart';
import '../design/approved_places.dart';
import '../design/buttons.dart';
import '../design/print_piece.dart';

final _chip = find.byType(DownloadedChip);
final _badge = find.byType(DownloadedOnlyBadge);

typedef _ChipState = ({
  String name,
  bool isOn,
  bool isFocused,
  EnterState enter,
});

const _chipStates = <_ChipState>[
  (name: 'off', isOn: false, isFocused: false, enter: enterWithoutInput),
  (name: 'on', isOn: true, isFocused: false, enter: enterWithoutInput),
  (name: 'focused', isOn: false, isFocused: true, enter: enterByTab),
];

void main() {
  setUpAll(loadAppFonts);

  _chipTests();
  _badgeTests();
}

void _chipTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    for (final state in _chipStates) {
      testWidgets(
        'the chip that is ${state.name} stands where the approved one '
        'does and fits there at both text sizes, $theme',
        (tester) async {
          await captureState(
            tester,
            page: 'downloaded_chip_$theme',
            state: state.name,
            enter: state.enter,
            builder: (_) => osmlApp(
              tokens,
              Stack(
                children: [
                  Positioned.fromRect(
                    rect: approvedDownloadedChip(isChosen: state.isOn).at,
                    child: DownloadedChip(isOn: state.isOn, onTap: () {}),
                  ),
                ],
              ),
            ),
            expectInState: (textScale) => _expectChip(tester, state, textScale),
          );
        },
      );
    }
  }
}

void _expectChip(WidgetTester tester, _ChipState state, double textScale) {
  expect(tester.takeException(), isNull);
  final approved = approvedDownloadedChip(isChosen: state.isOn);
  final approvedLetters = approved.letters!;
  final (:typed, :place) = lettersIn(tester, _chip);
  expect(typed, approved.typed);
  final letters = place.shift(approved.at.topLeft);
  expect(
    letters.left,
    closeTo(approvedLetters.left, approvedLetterTolerance),
    reason: 'at $textScale',
  );
  expect(letters.right, lessThanOrEqualTo(approved.at.right));
  if (textScale == 1) {
    expect(
      letters.width,
      closeTo(approvedLetters.width, approvedLetterTolerance),
    );
  }
  final ring = find.descendant(of: _chip, matching: find.byType(FocusRing));
  expect(tester.widget<FocusRing>(ring).isShown, state.isFocused);
}

void _badgeTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets(
      'the badge fits in one line under the name of an artist at both '
      'text sizes, $theme',
      (tester) async {
        await captureState(
          tester,
          page: 'downloaded_only_badge',
          state: theme,
          enter: enterWithoutInput,
          builder: (_) => osmlApp(
            tokens,
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 26, 18, 0),
              child: Column(
                crossAxisAlignment: .start,
                spacing: 12,
                children: [
                  Display('Mira Velde', step: .displaySmall),
                  DownloadedOnlyBadge(),
                ],
              ),
            ),
          ),
          expectInState: (textScale) {
            expect(tester.takeException(), isNull);
            expect(
              linesOf(tester, _badge).map((line) => line.text),
              contains('Showing downloaded only'),
              reason: 'at $textScale',
            );
            final place = tester.getRect(_badge);
            expect(place.left, 18);
            expect(place.right, lessThanOrEqualTo(372));
          },
        );
      },
    );
  }
}
