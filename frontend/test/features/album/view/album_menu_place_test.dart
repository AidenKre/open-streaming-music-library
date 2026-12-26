import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/ui/common/row_buttons.dart';
import 'package:frontend/ui/design/menu.dart';

import '../../../helpers/mouse.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/reduced_motion.dart';
import '../../../ui/shell/signed_in_stage.dart';

late SignedInStage _stage;

/// Where the menu of a row opens on the page in the frame, on a computer.
void main() {
  _stage = SignedInStage();
  _menuPlaceTests();
}

final _row = find.byKey(AlbumPage.rowKey('d1'));

Future<void> _openAlbum(WidgetTester tester) async {
  reduceMotion(tester);
  await _stage.show(
    tester,
    size: desktopWindow,
    overrides: [
      capabilitiesProvider.overrideWithValue(
        const Capabilities(platform: TargetPlatform.macOS),
      ),
    ],
  );
  navigationOf(
    tester,
  ).open(const OpenAlbum(AlbumScope(artistId: 1, albumId: 10)));
  await tester.pumpAndSettle();
}

void _menuPlaceTests() {
  testWidgets('a right click at x=900 on a row opens its menu there', (
    tester,
  ) async {
    await _openAlbum(tester);
    final place = Offset(900, tester.getCenter(_row).dy);

    await rightClickAt(tester, place);
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.byType(Menu)),
      offsetMoreOrLessEquals(place + const Offset(0, 4), epsilon: 0.1),
    );
    await teardownTree(tester);
  });

  testWidgets(
    "a press on the more button of a row opens its menu right below that "
    'button',
    (tester) async {
      await _openAlbum(tester);
      final mouse = await mouseAt(tester, tester.getCenter(_row));
      addTearDown(mouse.removePointer);
      await tester.pump();
      final more = find.descendant(
        of: _row,
        matching: find.byType(RowMoreButton),
      );
      final button = tester.getRect(more);
      expect(button.left, greaterThan(1100));

      await tester.tap(more);
      await tester.pump();
      // Something on the page goes on moving while the mouse is over it.
      await tester.pump(const Duration(seconds: 1));

      final menu = tester.getRect(find.byType(Menu));
      expect(menu.left, lessThanOrEqualTo(button.left));
      expect(menu.right, greaterThanOrEqualTo(button.right));
      expect(menu.top, closeTo(button.bottom + 4, 0.1));
      await teardownTree(tester);
    },
  );
}
