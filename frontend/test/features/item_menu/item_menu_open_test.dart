import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../ui/design/covered_page_sample.dart' show openOverSample;
import '../../ui/design/panel_stage.dart';
import 'item_menu_samples.dart';
import 'item_menu_stage.dart';

void main() {
  _placeTests();
  _closingTests();
}

final _track = menuSamples['track']!;

void _placeTests() {
  group('the place', () {
    testWidgets('of an anchored menu is right below its row, also in a narrow '
        'window', (tester) async {
      final stage = ItemMenuStage(tester);
      for (final window in [compactWindow, wideWindow]) {
        await stage.show(window: window);
        await stage.open(
          _track.state(isAnchored: true),
          anchor: const Rect.fromLTWH(24, 130, 300, 60),
        );
        expect(find.byType(Sheet), findsNothing);
        expect(tester.getTopLeft(find.byType(Menu)), const Offset(24, 194));
        expect(stage.area.isPlayerCovered.value, isFalse);
        await goBack(tester);
      }
    });

    testWidgets('of a sheet is on the tabs, over the mini player', (
      tester,
    ) async {
      final stage = ItemMenuStage(tester);
      await stage.show();
      await stage.open(_track.state(isAnchored: false));

      final sheet = tester.getRect(find.byType(Sheet));
      expect((sheet.left, sheet.right, sheet.bottom), (6.0, 384.0, 788.0));
      expect(stage.area.isPlayerCovered.value, isTrue);
      expect(find.byType(Menu), findsNothing);
    });

    testWidgets('of a sheet stays one in a wide window', (tester) async {
      final stage = ItemMenuStage(tester);
      await stage.show(window: wideWindow);
      await stage.open(_track.state(isAnchored: false));

      expect(find.byType(Sheet), findsOneWidget);
      expect(find.byType(Menu), findsNothing);
    });
  });
}

void _closingTests() {
  group('the menu closes', () {
    for (final isAnchored in [true, false]) {
      final form = isAnchored ? 'menu' : 'sheet';

      testWidgets('alone when its state does, below a panel too ($form)', (
        tester,
      ) async {
        final stage = ItemMenuStage(tester);
        await stage.show();
        await stage.open(_track.state(isAnchored: isAnchored));
        await openOverSample(
          tester,
          place: .centred,
          builder: (_) => const Text('A question'),
        );

        stage.state = _track.state(isAnchored: isAnchored, isOpen: false);
        await tester.pumpAndSettle();
        expect(stage.showsMenu, isFalse);
        expect(find.text('A question'), findsOneWidget);

        await goBack(tester);
        expect(find.text('A question'), findsNothing);
        expect(stage.showsPage, isTrue);
      });

      testWidgets('at once when its state is closed from the start ($form)', (
        tester,
      ) async {
        final stage = ItemMenuStage(tester);
        await stage.show();
        await stage.open(_track.state(isAnchored: isAnchored, isOpen: false));

        expect(stage.showsMenu, isFalse);
        expect(stage.showsPage, isTrue);
      });

      testWidgets('on back, and tells of the dismissal once ($form)', (
        tester,
      ) async {
        final stage = ItemMenuStage(tester);
        await stage.show();
        await stage.open(_track.state(isAnchored: isAnchored));
        await goBack(tester);

        expect(stage.showsMenu, isFalse);
        expect(stage.dismissals, 1);
        expect(stage.pressed, isEmpty);
      });
    }
  });
}
