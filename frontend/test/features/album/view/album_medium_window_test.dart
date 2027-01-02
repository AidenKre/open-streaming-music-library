import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/view/album_head_parts.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/item_cover.dart';

import '../../../helpers/pump_app.dart';
import '../../../helpers/reduced_motion.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/shell/signed_in_stage.dart';
import 'album_page_stage.dart' show albumState, selectingAlbum, showAlbum;

late SignedInStage _stage;

/// The head of an album in windows from 600 to 999 pixels wide.
void main() {
  _stage = SignedInStage();
  _inSightTests();
  _besideTests();
}

final _play = find.descendant(
  of: find.byType(AlbumPage),
  matching: buttonNamed('Play'),
);

void _inSightTests() {
  for (final width in [600.0, 800.0, 999.0]) {
    testWidgets('an album opened in a window of $width by 600 has its title, '
        'Play and a track above the player', (tester) async {
      reduceMotion(tester);
      await _stage.show(tester, size: Size(width, 600));
      await _stage.play(tester);
      navigationOf(
        tester,
      ).open(const OpenAlbum(AlbumScope(artistId: 1, albumId: 10)));
      await tester.pumpAndSettle();

      final player = tester.getRect(find.byType(MiniPlayerSection));
      for (final part in [find.byType(AlbumNames), _play.hitTestable()]) {
        expect(part, findsOneWidget);
        expect(tester.getRect(part).bottom, lessThan(player.top));
      }
      expect(
        tester.getRect(find.byKey(AlbumPage.rowKey('d1'))).top,
        lessThan(player.top),
      );
      await teardownTree(tester);
    });
  }
}

void _besideTests() {
  testWidgets('from 600 pixels on the names stand beside the cover, and in '
      'select mode without the buttons', (tester) async {
    for (final (width, isBeside) in [(599.0, false), (600.0, true)]) {
      final window = Size(width, 1400);
      await showAlbum(tester, albumState(), window: window);
      final cover = tester.getRect(find.byType(ItemCover));
      final title = tester.getRect(find.byType(AlbumNames));
      expect(title.left > cover.right, isBeside, reason: '$width');
      expect(title.top > cover.bottom, !isBeside, reason: '$width');
      expect(find.byType(AlbumPlayRow), findsOneWidget);

      await showAlbum(tester, selectingAlbum({1}), window: window);
      expect(tester.getRect(find.byType(ItemCover)), cover);
      expect(find.byType(AlbumPlayRow), findsNothing);
    }
  });
}
