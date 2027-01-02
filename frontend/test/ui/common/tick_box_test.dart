import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/album_row.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/cover_tick_box.dart';
import 'package:frontend/ui/common/row_parts.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart' show named, pressKey;
import '../../helpers/typed_parts.dart';
import 'track_row_stage.dart';

final _inRow = find.byType(RowTickBox);
final _onCover = find.byType(CoverTickBox);

/// A row that takes no press but a tap.
Widget _row(String title, TickBoxLook look, [ValueChanged<String>? onTap]) =>
    AlbumRow(
      key: ValueKey('row $title'),
      id: 'row $title',
      cover: const SizedBox.expand(),
      title: title,
      tickBox: look,
      onTap: onTap ?? (_) {},
    );

/// A card that takes no press but a tap.
Widget _card(String title, TickBoxLook look, [ValueChanged<String>? onTap]) =>
    SizedBox(
      width: 180,
      child: Card(
        key: ValueKey('card $title'),
        id: 'card $title',
        kind: .album,
        cover: const SizedBox.expand(),
        title: title,
        tickBox: look,
        onTap: onTap ?? (_) {},
      ),
    );

void main() {
  setUpAll(loadAppFonts);

  _lookTests();
  _pressTests();
  _sizeTests();
}

void _lookTests() {
  for (final look in TickBoxLook.values) {
    final (:inRow, :onCover, :ink, :coverInk) = switch (look) {
      .ticked => (
        inRow: '[√]',
        onCover: '√',
        ink: OsmlColor.firstInk,
        coverInk: OsmlColor.textInverse,
      ),
      .empty => (
        inRow: '[]',
        onCover: '',
        ink: OsmlColor.textMuted,
        coverInk: null,
      ),
      .unpickable => (
        inRow: '[-]',
        onCover: '-',
        ink: OsmlColor.textMuted,
        coverInk: OsmlColor.textMuted,
      ),
    };
    final weight = look == .ticked ? equals(800) : lessThan(600);

    testWidgets('a box that is ${look.name} is drawn and spoken as such, in a '
        'row and on a cover', (tester) async {
      await showRow(tester, _row('Night Drive', look));
      expect(typedIn(tester, _inRow), inRow);
      final typed = textStylesIn(tester, _inRow).single;
      expect(typed.color, OsmlTokens.dark.color(ink));
      expect(typed.fontWeight!.value, weight);
      _expectSpoken(tester, look);

      await showRow(tester, _card('Night Drive', look));
      expect(typedIn(tester, _onCover), onCover);
      for (final mark in textStylesIn(tester, _onCover)) {
        expect(mark.color, OsmlTokens.dark.color(coverInk!));
        expect(mark.fontWeight!.value, weight);
      }
      _expectSpoken(tester, look);
    });
  }
}

void _expectSpoken(WidgetTester tester, TickBoxLook look) {
  expect(spokenLabels(tester), ['Album, Night Drive']);
  expect(
    spokenNode('Album, Night Drive'),
    isSemantics(
      hasCheckedState: true,
      isChecked: look == .ticked,
      hasEnabledState: true,
      isEnabled: look != .unpickable,
      hasTapAction: look != .unpickable,
    ),
  );
}

void _pressTests() {
  testWidgets('a box in a row and one on a cover report a press by finger, key '
      'and screen reader, one that cannot be picked reports none and is passed '
      'over', (tester) async {
    for (final (build, box, kind) in [
      (_row, _inRow, 'row'),
      (_card, _onCover, 'card'),
    ]) {
      final presses = <String>[];
      final picked = ['$kind Salt Line', '$kind Night Drive'];
      await showRow(
        tester,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            build('Salt Line', .empty, presses.add),
            build('Soft Moon', .unpickable, presses.add),
            build('Night Drive', .ticked, presses.add),
          ],
        ),
        top: 0,
      );

      for (final title in ['Salt Line', 'Soft Moon', 'Night Drive']) {
        await tester.tap(
          find.descendant(of: named('$kind $title'), matching: box),
          // The row or the card takes the press for its box.
          warnIfMissed: false,
        );
      }
      expect(presses, picked);

      presses.clear();
      for (var stop = 0; stop < 2; stop++) {
        await pressKey(tester, LogicalKeyboardKey.tab);
        await pressKey(tester, LogicalKeyboardKey.space);
      }
      expect(presses, picked);

      presses.clear();
      tester.semantics.tap(find.semantics.byLabel('Album, Night Drive'));
      expect(presses, picked.skip(1));
      await dropFocus(tester);
    }
  });
}

void _sizeTests() {
  testWidgets('a box in a row and one on a cover are typed larger with the '
      'text, up to 130%', (tester) async {
    for (final (part, box) in [
      (_row('Night Drive', .ticked), _inRow),
      (_card('Night Drive', .ticked), _onCover),
    ]) {
      final sizes = <double, List<Size>>{};
      for (final scale in [1.0, 1.3, 2.0]) {
        setTextScale(tester, scale);
        await showRow(tester, part);
        sizes[scale] = [tester.getSize(box), ...textSizesIn(tester, box)];
      }

      for (final (index, plain) in sizes[1.0]!.indexed) {
        expect(sizes[1.3]![index].width, greaterThan(plain.width));
      }
      expect(sizes[2.0], sizes[1.3]);
    }
  });
}
