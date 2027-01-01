import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/notifications/notifications.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/activity/activity_registration.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:frontend/ui/design/dismiss_button.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/settings_rows.dart';

import '../../helpers/activity_fakes.dart' show testValue;
import '../../helpers/pump_app.dart';
import '../../helpers/reduced_motion.dart';
import '../design/buttons.dart' show buttonNamed;
import 'signed_in_stage.dart';

late SignedInStage _stage;

void main() {
  _stage = SignedInStage();
  _popupTests();
  _bannerCloseTests();
  _reachedTests();
  _blockedTests();
  _numberTests();
}

final _sheet = find.byType(Sheet);

Finder _inSheet(Finder part) => find.descendant(of: _sheet, matching: part);

Finder _bellShows(String text) =>
    find.descendant(of: find.byType(Bell), matching: find.text(text));

Finder _dismisses(String title) => find.byWidgetPredicate(
  (part) => part is DismissButton && part.label == 'Dismiss $title',
);

Future<void> _tap(WidgetTester tester, Finder part) async {
  await tester.tap(part);
  await tester.pumpAndSettle();
}

/// The feed over items the test sets, in place of the app's own sources.
final _items = testValue(const <ActivityItem>[]);

Override get _onlyItems => activitySourcesProvider.overrideWithValue([
  Provider((ref) => ref.watch(_items)),
]);

ActivityItem _item(int number) => ActivityItem(
  id: '$number',
  kind: ActivityKind.download,
  severity: ActivitySeverity.info,
  title: 'Item $number',
  endedTitle: 'Item $number ended',
  isWork: false,
);

Future<void> _report(WidgetTester tester, int count) async {
  scopeOf(
    tester,
  ).read(_items.notifier).set([for (var i = 0; i < count; i++) _item(i)]);
  await tester.pumpAndSettle();
}

void _popupTests() {
  testWidgets('a tap on a banner opens the pop-up, which opens again after '
      'Escape', (tester) async {
    await _stage.show(tester, hasActivities: true);
    _stage.harness.offline.set(true);
    await tester.pumpAndSettle();

    for (var time = 0; time < 2; time++) {
      await _tap(tester, find.text('Offline'));
      expect(_sheet, findsOneWidget, reason: '$time');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_sheet, findsNothing, reason: '$time');
    }
    await teardownTree(tester);
  });

  testWidgets('the bell of a phone opens the pop-up, which follows the feed '
      'while the page is covered, and Close closes it', (tester) async {
    await _stage.show(tester, hasActivities: true, overrides: [_onlyItems]);
    await _tap(tester, find.byType(Bell));
    expect(_inSheet(find.text('Nothing needs your attention')), findsOneWidget);

    await _report(tester, 1);
    expect(_inSheet(find.text('Item 0')), findsOneWidget);
    await _tap(tester, buttonNamed('Close'));
    expect(_sheet, findsNothing);
    await teardownTree(tester);
  });
}

void _bannerCloseTests() {
  testWidgets('the x of a banner hides only the banner: the bell keeps its '
      'number, and the pop-up its row', (tester) async {
    final kept = await _stage.song(tester, 'd1');
    await _stage.show(
      tester,
      hasActivities: true,
      size: desktopWindow,
      overrides: [
        staleDownloadsProvider.overrideWith((ref) => Stream.value([kept])),
      ],
    );
    _stage.harness.offline.set(true);
    await tester.pumpAndSettle();
    expect(_bellShows('2'), findsOneWidget);
    expect(
      tester.getRect(find.byType(Bell)).right,
      lessThan(tester.getRect(find.byType(ShuffleLibraryButton)).left),
    );

    await _tap(tester, _dismisses('Offline'));
    expect(_dismisses('Offline'), findsNothing);
    expect(_bellShows('2'), findsOneWidget);
    await _tap(tester, find.byType(Bell));
    expect(_inSheet(find.text('Offline')), findsOneWidget);

    await teardownTree(tester);
  });
}

void _reachedTests() {
  testWidgets('Review of an edit conflict closes the pop-up and shows the '
      'list of conflicts', (tester) async {
    await _stage.show(
      tester,
      hasActivities: true,
      overrides: [
        pendingEditCountsProvider.overrideWith(
          (ref) => Stream.value((pending: 0, conflicted: 1, rejected: 0)),
        ),
        conflictedEditIssuesProvider.overrideWith(
          (ref) => const [EditIssue(entryId: 1, name: 'Naima')],
        ),
      ],
    );
    await _tap(tester, find.byType(Bell));
    await _tap(tester, buttonNamed('Review'));

    expect(_sheet, findsNothing);
    expect(find.text('Naima').hitTestable(), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('Review of the changed downloads reaches the sheet with '
      'Re-download and Dismiss', (tester) async {
    final kept = await _stage.song(tester, 'd1');
    await _stage.show(
      tester,
      hasActivities: true,
      overrides: [
        staleDownloadsProvider.overrideWith((ref) => Stream.value([kept])),
      ],
    );
    await _tap(tester, find.byType(Bell));
    await _tap(tester, buttonNamed('Review'));

    expect(find.byType(DownloadsPage), findsOneWidget);
    expect(_sheet, findsNothing);
    await _tap(tester, find.byKey(reviewChangedDownloadsKey));
    expect(buttonNamed('Re-download').hitTestable(), findsOneWidget);
    expect(buttonNamed('Dismiss').hitTestable(), findsOneWidget);
    await teardownTree(tester);
  });
}

void _blockedTests() {
  for (final (reason, title, answers) in [
    (
      ServerBlockedReason.differentServer,
      'Different server',
      ['Reset and reconnect', 'Reset and disconnect'],
    ),
    (ServerBlockedReason.signedOut, 'Signed out', ['Sign in']),
  ]) {
    testWidgets('the item of a blocked server leads to its answers: $title', (
      tester,
    ) async {
      // The page of the answers rains until motion is reduced.
      reduceMotion(tester);
      _stage.session.serverBlocked = reason;
      await _stage.show(tester, hasActivities: true);
      _stage.service.blocked.value = reason;
      _stage.harness.offline.set(true);
      await tester.pumpAndSettle();
      expect(find.text('Offline'), findsNothing);

      await _tap(tester, find.text(title));
      await _tap(tester, buttonNamed('Review'));

      for (final answer in answers) {
        expect(buttonNamed(answer).hitTestable(), findsOneWidget);
      }
      await teardownTree(tester);
    });
  }
}

DestinationSwitch _settingsOnItsTab() =>
    (destination) => destination is OpenSettings
    ? OpensPage(openSettings())
    : answerTo(destination);

void _numberTests() {
  testWidgets('Settings, the bell and the pop-up give the same number after '
      'each change, and the row in Settings opens the pop-up', (tester) async {
    await _stage.show(
      tester,
      hasActivities: true,
      size: const Size(1280, 2400),
      overrides: [
        _onlyItems,
        settingsRowsOverride,
        destinationSwitchProvider.overrideWithValue(_settingsOnItsTab()),
      ],
    );
    navigationOf(tester).open(const OpenSettings());
    await tester.pumpAndSettle();

    for (final (count, sentence) in [
      (0, 'Nothing needs your attention'),
      (1, '1 needs your attention'),
      (12, '12 need your attention'),
    ]) {
      await _report(tester, count);
      // A closed banner is still one that needs attention.
      if (count > 0) {
        await _tap(
          tester,
          find
              .descendant(
                of: find.byType(BannerRegion),
                matching: find.byType(DismissButton),
              )
              .first,
        );
      }

      expect(find.text(sentence), findsOneWidget, reason: '$count');
      expect(
        find.descendant(
          of: find.byType(Bell),
          matching: find.textContaining(RegExp('[0-9]')),
        ),
        count == 0 ? findsNothing : findsOneWidget,
      );
      if (count > 0) expect(_bellShows('$count'), findsOneWidget);
      await _tap(
        tester,
        find.descendant(
          of: find.byKey(settingsRowKey('notifications')),
          matching: buttonNamed('Open'),
        ),
      );
      expect(_sheet, findsOneWidget, reason: '$count');
      for (var i = 0; i < count; i++) {
        expect(_inSheet(find.text('Item $i')), findsOneWidget);
      }
      if (count == 0) expect(_inSheet(find.text(sentence)), findsOneWidget);
      await _tap(tester, buttonNamed('Close'));
    }
    await teardownTree(tester);
  });
}
