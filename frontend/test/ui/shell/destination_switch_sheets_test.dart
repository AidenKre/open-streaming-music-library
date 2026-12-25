import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/deletion_review/view/deletion_review_sheet.dart';
import 'package:frontend/features/get_info/view/edit_issues_sheet.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/services/lastfm/lastfm_links.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/widgets/full_player.dart';

import '../../helpers/pump_app.dart';
import 'destination_switch_harness.dart';

void main() {
  _sheets();
  _itemMenu();
  _deletionReview();
  _editIssues();
  _opener();
  _flows();
}

void _sheets() {
  group('old sheets', () {
    testWidgets('the player opens the full player above the shell, and the '
        'queue closes it', (tester) async {
      final h = await SwitchHarness.pump(tester);
      expect(await h.onSession(const OpenPlayer()), isA<FullPlayer>());
      await h.open(const OpenQueue());
      await tester.pumpAndSettle();
      expect(find.byType(FullPlayer), findsNothing);
      await teardownTree(tester);
    });
  });
}

void _itemMenu() {
  group('the item menu', () {
    testWidgets('opens at the row, and is about all that the row is', (
      tester,
    ) async {
      final subjects = <ItemMenuSubject>{
        LibraryItemSubject(songScope),
        QueueEntrySubject(entryId: 7, scope: songScope),
        const LibraryItemSubject(albumScope),
      };
      final h = await SwitchHarness.pump(tester);
      for (final subject in subjects) {
        await h.open(
          OpenItemMenu(subject, const Rect.fromLTWH(20, 30, 200, 40)),
        );
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.byType(Menu)), const Offset(20, 74));
        expect(h.state.pages, isEmpty);
        await tester.tap(find.text('Play'));
        await tester.pumpAndSettle();
        expect(find.byType(Menu), findsNothing);
      }

      expect(h.menus, subjects);
      await teardownTree(tester);
    });
  });
}

void _deletionReview() {
  testWidgets('a deletion review opens in the frame for the request it was '
      'asked for', (tester) async {
    final h = await SwitchHarness.pump(tester);
    await h.open(OpenDeletionReview(deletion));
    await tester.pumpAndSettle();
    expect(h.reviews, [deletion]);
    expect(find.byType(DeletionReviewSheet), findsOneWidget);

    expect(h.area.close(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(DeletionReviewSheet), findsNothing);
    await teardownTree(tester);
  });
}

void _editIssues() {
  testWidgets('the edit conflict opens the sheet of the edits to review in the '
      'frame', (tester) async {
    final h = await SwitchHarness.pump(tester);
    await h.open(const OpenEditConflict());
    await tester.pumpAndSettle();
    expect(find.byType(EditIssuesSheet), findsOneWidget);
    expect(find.text('Nothing to review'), findsOneWidget);

    expect(h.area.close(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(EditIssuesSheet), findsNothing);
    await teardownTree(tester);
  });
}

void _opener() {
  group("the switch's opener", () {
    testWidgets('says what takes the place of the screen, and opens', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      final opener = SwitchOpener(h.context, h.ref);
      for (final row in destinationRows) {
        expect(
          opener.takesPlaceOfScreen(row.destination),
          row.takesPlace,
          reason: '${row.destination.runtimeType}',
        );
      }
      expect(h.state.pages, isEmpty);

      opener.open(const OpenAlbum(albumScope));
      expect(h.state.pages, [const OpenAlbum(albumScope)]);
      await teardownTree(tester);
    });

    testWidgets('opens the item menu in the panel area of the frame, which '
        'closes it', (tester) async {
      final h = await SwitchHarness.pump(tester);
      SwitchOpener(h.context, h.ref).open(
        const OpenItemMenu(
          LibraryItemSubject(albumScope),
          Rect.fromLTWH(20, 30, 200, 40),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Menu), findsOneWidget);

      expect(h.area.close(), isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(Menu), findsNothing);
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
      expect(h.state.pages, isEmpty);
      await teardownTree(tester);
    });

    testWidgets('an external link goes to the system browser and opens no '
        'page', (tester) async {
      final h = await SwitchHarness.pump(tester);
      await h.open(const OpenExternalLink(LastfmTermsLink()));
      expect(h.browser.opened, [lastfmTermsUri]);
      expect(h.state.pages, isEmpty);
      expect(h.top.isFirst, isTrue);
      await teardownTree(tester);
    });

    testWidgets('an external link that no browser opens is told in a toast, '
        'and one that opens is not', (tester) async {
      final h = await SwitchHarness.pump(tester);
      await h.open(const OpenExternalLink(LastfmTermsLink()));
      await tester.pumpAndSettle();
      expect(find.byType(Toast), findsNothing);

      h.browser.answer = false;
      await h.open(const OpenExternalLink(LastfmTermsLink()));
      await tester.pumpAndSettle();
      expect(
        tester.widget<Toast>(find.byType(Toast)).title,
        "Couldn't open your browser.",
      );
      await teardownTree(tester);
    });
  });
}
