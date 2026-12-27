import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/browse/browse_pages.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The list the Library starts with and the lists above it.
void main() {
  _stage = SignedInStage();
  _firstVisitTests();
}

final _artists = find.byType(ArtistsBrowsePage, skipOffstage: false);
final _albums = find.byType(AlbumsBrowsePage, skipOffstage: false);

Future<void> _pressAlbumsOnHome(WidgetTester tester) async {
  final entry = find.byKey(const ValueKey('entry.albums'));
  await tester.ensureVisible(entry);
  await tester.pumpAndSettle();
  await tester.tap(entry);
  await tester.pumpAndSettle();
}

void _firstVisitTests() {
  testWidgets('the artists are not built before the Library is shown, and are '
      'kept from then on', (tester) async {
    await _stage.show(tester);
    expect(_artists, findsNothing);
    await tapFrameTab(tester, 'Search');
    expect(_artists, findsNothing);

    await tapFrameTab(tester, 'Library');
    final kept = tester.element(_artists);
    for (final tab in ['Home', 'Search', 'Library']) {
      await tapFrameTab(tester, tab);
      expect(tester.element(_artists), same(kept), reason: 'on $tab');
    }
    await teardownTree(tester);
  });

  testWidgets('Albums pressed on Home builds the Library with one page on it, '
      'and pressed again shows that page', (tester) async {
    await _stage.show(tester);
    expect(_artists, findsNothing);

    await _pressAlbumsOnHome(tester);
    final (artists, albums) = (
      tester.element(_artists),
      tester.element(_albums),
    );
    await tapFrameTab(tester, 'Home');
    await _pressAlbumsOnHome(tester);

    expect(navigationStateOf(tester).tab, ShellTab.library);
    expect(navigationStateOf(tester).pages, const [
      OpenLibrary(tab: MediaKind.albums),
    ]);
    expect(tester.element(_albums), same(albums));
    expect(tester.element(_artists), same(artists));
    await teardownTree(tester);
  });
}
