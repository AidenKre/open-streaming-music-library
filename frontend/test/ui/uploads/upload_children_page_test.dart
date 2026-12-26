// The files page of an unpacked ZIP: a next server page that failed is
// told in words with a way to ask again, never a spinner that waits for
// nothing. Widget tests over a fake controller.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/ui/uploads/upload_children_page.dart';
import 'package:frontend/ui/uploads/uploads_controller.dart';

import '../../helpers/upload_intent_record.dart' show uploadChildRow;
import '../fake_uploads_controls.dart';

void main() {
  testWidgets('a failed next page says so and offers Try again; a rebuild '
      'asks for nothing', (tester) async {
    final parent = fakeUploadRow('zip', name: 'album.zip', children: true);
    final fake = FakeUploadsControls(overview: fakeUploadsOverview([parent]));
    fake.childrenMore.add('zip');
    fake.childrenFailed.add('zip');
    fake.setChildren(
      'zip',
      ChildListLoaded(
        ZipChildren(
          children: [for (var k = 0; k < 3; k++) uploadChildRow('c$k')],
          valid: 0,
          failed: 0,
          checking: 3,
          cancelled: 0,
          skipped: null,
        ),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: UploadChildrenPage(controls: fake, parent: parent),
      ),
    );
    expect(find.text("Couldn't load more files."), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Try again'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    fake.set();
    await tester.pump();
    expect(fake.calls.where((c) => c.startsWith('loadMoreChildren')), isEmpty);
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await tester.pump();
    expect(fake.calls, ['loadMoreChildren zip retry']);
  });

  group('while transfers are paused', () {
    const why = "Can't reach your server right now.";
    final parent = fakeUploadRow('zip', name: 'album.zip', children: true);

    Future<void> show(
      WidgetTester tester, {
      required bool paused,
      required ChildListState list,
    }) async {
      final fake = FakeUploadsControls(
        overview: fakeUploadsOverview([parent], transfersPaused: paused),
      );
      fake.setChildren('zip', list);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: UploadChildrenPage(controls: fake, parent: parent),
          ),
        ),
      );
    }

    ChildListState reviewable() => ChildListLoaded(
      ZipChildren(
        children: [uploadChildRow('c0', offersReviewTags: true)],
        valid: 0,
        failed: 0,
        checking: 1,
        cancelled: 0,
        skipped: null,
      ),
    );

    void expectOffWithReason(WidgetTester tester, Finder button) {
      expect(tester.widget<TextButton>(button).onPressed, isNull);
      final tip = find.ancestor(of: button, matching: find.byType(Tooltip));
      expect(tip, findsOneWidget);
      expect(tester.widget<Tooltip>(tip).message, why);
    }

    testWidgets('Review tags is off and says why', (tester) async {
      await show(tester, paused: true, list: reviewable());
      expectOffWithReason(
        tester,
        find.widgetWithText(TextButton, 'Review tags'),
      );
    });

    testWidgets('Review tags is on while they are not paused', (tester) async {
      await show(tester, paused: false, list: reviewable());
      final button = find.widgetWithText(TextButton, 'Review tags');
      expect(tester.widget<TextButton>(button).onPressed, isNotNull);
      expect(
        find.ancestor(of: button, matching: find.byType(Tooltip)),
        findsNothing,
      );
    });

    testWidgets('Try again after a failed load is off and says why', (
      tester,
    ) async {
      await show(tester, paused: true, list: const ChildListFailed());
      expectOffWithReason(tester, find.widgetWithText(TextButton, 'Try again'));
    });

    testWidgets('Try again after a failed load is on while they are not '
        'paused', (tester) async {
      await show(tester, paused: false, list: const ChildListFailed());
      final button = find.widgetWithText(TextButton, 'Try again');
      expect(tester.widget<TextButton>(button).onPressed, isNotNull);
      expect(
        find.ancestor(of: button, matching: find.byType(Tooltip)),
        findsNothing,
      );
    });
  });
}
