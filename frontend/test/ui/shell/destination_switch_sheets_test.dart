import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/get_info_page.dart';
import 'package:frontend/ui/manage_library/deletion_review_sheet.dart';
import 'package:frontend/ui/tracks_page.dart';
import 'package:frontend/ui/widgets/full_player.dart';

import '../../helpers/pump_app.dart';
import 'destination_switch_harness.dart';

void main() {
  _sheets();
  _itemMenu();
  _flows();
}

void _sheets() {
  group('old sheets', () {
    testWidgets('the player and the queue open the full player above the '
        'shell', (tester) async {
      final h = await SwitchHarness.pump(tester);
      expect(await h.onSession(const OpenPlayer()), isA<FullPlayer>());
      expect(await h.onSession(const OpenQueue()), isA<FullPlayer>());
      await teardownTree(tester);
    });

    testWidgets('the edit conflict opens the old review list', (tester) async {
      final h = await SwitchHarness.pump(tester);
      await h.open(const OpenEditConflict());
      expect(h.top(h.session), isA<ModalBottomSheetRoute<dynamic>>());
      await tester.pumpAndSettle();
      expect(find.text('Nothing to review'), findsOneWidget);
      await teardownTree(tester);
    });

    testWidgets('a deletion review previews the requested tracks and is '
        'disposed when its sheet closes', (tester) async {
      final h = await SwitchHarness.pump(tester);
      final sheet =
          await h.onSession(OpenDeletionReview(deletion))
              as DeletionReviewSheet;
      expect(sheet.review, same(h.review));
      expect(sheet.details, deletion.details);
      expect(h.reviewedSelection, same(h.selection));
      expect(h.selection.calls, ['select u1 3']);
      expect(h.review.calls, ['requestPreview']);

      h.closeAll();
      await tester.idle();
      expect(h.review.calls, ['requestPreview', 'dispose']);
      expect(h.selection.calls, ['select u1 3', 'dispose']);
      await teardownTree(tester);
    });
  });
}

/// Opens the menu on [subject] and builds its sheet.
Future<SwitchHarness> _menu(
  WidgetTester tester,
  ItemMenuSubject subject,
) async {
  final h = await SwitchHarness.pump(tester);
  await h.open(OpenItemMenu(subject, Rect.zero));
  expect(h.top(h.session), isA<ModalBottomSheetRoute<dynamic>>());
  await tester.pumpAndSettle();
  return h;
}

/// Taps [label] and returns what the tab navigator was then given.
Future<Widget> _tapToPage(
  WidgetTester tester,
  SwitchHarness h,
  String label,
) async {
  await tester.tap(find.text(label));
  await tester.idle();
  final route = h.top(h.tab);
  expect(route.isFirst, isFalse, reason: '$label opens a page');
  return SwitchHarness.pageOf(route);
}

void _itemMenu() {
  group('old item menu', () {
    testWidgets('a track row and a queue row act on their track', (
      tester,
    ) async {
      for (final subject in <ItemMenuSubject>[
        LibraryItemSubject(songScope),
        QueueEntrySubject(entryId: 7, scope: songScope),
      ]) {
        final h = await _menu(tester, subject);
        expect(find.text('Get Info'), findsOneWidget);
        expect(find.text('Delete download'), findsOneWidget);
        await tester.tap(find.text('Add to Queue'));
        await tester.idle();
        expect(h.actions.calls, ['addToQueue track(u1)'], reason: '$subject');
        await teardownTree(tester);
      }
    });

    testWidgets('Get Info on a track opens its old inspector', (tester) async {
      final h = await _menu(tester, LibraryItemSubject(songScope));
      final page = await _tapToPage(tester, h, 'Get Info') as GetInfoPage;
      expect(page.track, same(song));
      await teardownTree(tester);
    });

    testWidgets('an album row goes to the album', (tester) async {
      final h = await _menu(tester, const LibraryItemSubject(albumScope));
      final page = await _tapToPage(tester, h, 'Go to album') as Scaffold;
      expect((page.body! as TracksPage).album, albumScope);
      await teardownTree(tester);
    });

    testWidgets('an artist row goes to the artist', (tester) async {
      final h = await _menu(tester, const LibraryItemSubject(artistScope));
      final page = await _tapToPage(tester, h, 'Go to artist') as Scaffold;
      expect((page.body! as AlbumsPage).artistId, 4);
      await teardownTree(tester);
    });
  });
}

void _flows() {
  group('handled directly', () {
    testWidgets('convert on a track starts the old convert flow', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      await h.open(OpenConvert(songScope));
      expect(h.conversions.calls, ['begin u1 null null', 'end u1']);
      expect(h.top(h.tab).isFirst, isTrue);
      await teardownTree(tester);
    });

    testWidgets('an external link goes to the system browser and opens no '
        'page', (tester) async {
      final h = await SwitchHarness.pump(tester);
      await h.open(OpenExternalLink(link));
      expect(h.browser.opened, [link]);
      expect(h.top(h.tab).isFirst, isTrue);
      expect(h.top(h.session).isFirst, isTrue);
      await teardownTree(tester);
    });

    testWidgets('an address outside Last.fm opens nothing', (tester) async {
      final h = await SwitchHarness.pump(tester);
      await h.open(OpenExternalLink(Uri.parse('https://example.com/terms')));
      expect(h.browser.opened, isEmpty);
      await teardownTree(tester);
    });
  });
}
