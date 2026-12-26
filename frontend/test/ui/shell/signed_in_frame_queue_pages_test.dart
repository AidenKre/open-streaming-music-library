import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/widgets/full_player.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import 'app_frame_stage.dart' show setWindow;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// What becomes of the pages on the Queue tab when the window grows.
void main() {
  _stage = SignedInStage();
  _grownWindowTests();
}

void _grownWindowTests() {
  // Without and with room for a queue beside the page.
  for (final size in const [Size(1100, 800), desktopWindow]) {
    testWidgets('an album opened on the Queue tab stays on screen in every '
        'frame while the window grows to ${size.width}, no player opens, and '
        'Back shows Home', (tester) async {
      await _stage.show(tester);
      await tapFrameTab(tester, 'Queue');
      effectsOf(
        tester,
      ).open(const OpenAlbum(AlbumScope(artistId: 1, albumId: 10)));
      await tester.pumpAndSettle();

      setWindow(tester, size);
      do {
        await tester.pump();
        expect(find.byType(AlbumPage), findsOneWidget);
        expect(find.byType(HomePage), findsNothing);
      } while (tester.binding.hasScheduledFrame);
      expect(find.byType(FullPlayer), findsNothing);
      expect(navigationStateOf(tester).tab, ShellTab.home);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AlbumPage), findsNothing);
      expect(find.byType(HomePage), findsOneWidget);

      setWindow(tester, phoneWindow);
      await tester.pumpAndSettle();
      await tapFrameTab(tester, 'Queue');
      expect(find.byType(QueuePage), findsOneWidget);
      await teardownTree(tester);
    });
  }
}
