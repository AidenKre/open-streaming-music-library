import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/notifications/notifications.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/scenarios/fakes/notifications_fakes.dart';
import 'package:frontend/ui/design/notice_banner.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import '../../../ui/shell/sample_app_frame.dart';

void main() {
  setUpAll(loadAppFonts);

  _bannerRenders();
  _popupRenders();
}

const _page = PageTemplate(PageSpec(title: PageTitle('Library'), body: []));

/// An item with the words of the approved pages.
ActivityItem _item(
  ActivityKind kind,
  ActivitySeverity severity,
  String title, {
  String? detail,
  double? progress,
  bool leads = true,
  String? ended,
}) => ActivityItem(
  id: kind.name,
  kind: kind,
  severity: severity,
  title: title,
  detail: detail,
  progress: progress,
  destination: leads ? const OpenDownloads() : null,
  endedTitle: ended ?? 'No $title',
  isWork: false,
);

/// [item] with its banner closed.
ActivityItem _closed(ActivityItem item) =>
    item.flagged(cleared: false, dismissedFromBanner: true);

/// The banners of each state, with what the offline one says in a window of
/// this width.
Map<String, List<ActivityItem>> _banners(double width) {
  final offline = _item(
    .offline,
    .warning,
    'Offline',
    detail: width == compactWindow.width
        ? 'Only 70 downloaded tracks can play'
        : 'Only 70 downloaded tracks play',
  );
  final changed = _item(
    .staleDownloads,
    .info,
    '3 downloads changed on the server',
  );
  final waiting = _item(.waitingEdits, .info, '1 edit pending', leads: false);
  return {
    'quiet': const [],
    'one': [offline],
    'many': [offline, changed, waiting],
    'dismissed': [offline, _closed(changed), _closed(waiting)],
    'job': [_item(.upload, .info, 'Uploading Night Glass', progress: 0.4)],
  };
}

/// The pop-up of the approved page, and one with each kind of row.
Map<String, List<ActivityItem>> _popups() {
  final offline = _item(
    .offline,
    .warning,
    'Offline',
    ended: 'The server can be reached again',
    detail:
        'Only the 70 downloaded tracks can play. The rest comes back when '
        'the server can be reached.',
    leads: false,
  );
  final conflicts = _item(
    .editsToAnswer,
    .error,
    '2 edit conflicts',
    detail:
        'The server changed tracks you edited. Keep your edits or take the '
        'server version.',
  );
  final changed = _item(
    .staleDownloads,
    .info,
    '3 downloads changed on the server',
    detail: 'Their audio, tags or artwork changed since you downloaded them.',
  );
  final waiting = _item(.waitingEdits, .info, '1 edit pending', leads: false);
  return {
    'popup': [offline, conflicts, changed],
    'popup_over': [
      conflicts,
      waiting,
      offline.flagged(cleared: true, dismissedFromBanner: false),
    ],
  };
}

void _expectBell(WidgetTester tester, Size window) {
  final width = tester.getSize(find.byType(Bell)).width;
  if (window.width == 390) {
    expect(width, lessThanOrEqualTo(64.1));
  } else {
    expect(width, moreOrLessEquals(84, epsilon: 0.1));
  }
}

void _bannerRenders() {
  for (final name in _banners(0).keys) {
    testWidgets('the banners and the bell are drawn: $name', (tester) async {
      for (final window in const [compactWindow, wideWindow]) {
        final items = _banners(window.width)[name]!;
        await drawInSampleFrame(
          tester,
          _page,
          page: 'notifications',
          name: name,
          windows: [window],
          hasNotifications: true,
          overrides: [ScenarioReports(items).asOverride],
          expectDrawn: (window) => _expectDrawn(tester, window, items),
        );
        await tester.pumpWidget(const SizedBox());
      }
    });
  }
}

void _expectDrawn(WidgetTester tester, Size window, List<ActivityItem> items) {
  _expectBell(tester, window);
  final banner = find.byType(NoticeBanner);
  if (items.isEmpty) {
    expect(banner, findsNothing);
    return;
  }
  final rect = tester.getRect(banner);
  final (left, right) = window.width == compactWindow.width
      ? (10.0, 380.0)
      : (880.0, 1216.0);
  expect(rect.left, moreOrLessEquals(left, epsilon: 0.1));
  expect(rect.right, moreOrLessEquals(right, epsilon: 0.1));
}

void _popupRenders() {
  for (final MapEntry(key: name, value: items) in _popups().entries) {
    testWidgets('the pop-up is drawn: $name', (tester) async {
      late WidgetRef openerRef;
      await drawInSampleFrame(
        tester,
        Consumer(
          builder: (_, ref, _) {
            openerRef = ref;
            return _page;
          },
        ),
        page: 'notifications',
        name: name,
        hasNotifications: true,
        overrides: [ScenarioReports(items).asOverride],
        prepare: (_) async {
          ProviderScope.containerOf(
            tester.element(find.byWidget(_page)),
          ).read(notificationsCommandsProvider).openPopup();
          openNotifications(tester.element(find.byWidget(_page)), openerRef);
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
        },
        expectDrawn: (window) {
          final width = window.width == 390 ? 370.0 : 740.0;
          expect(
            tester.getRect(find.byType(Sheet)).width,
            moreOrLessEquals(width, epsilon: 0.1),
          );
          expect(buttonNamed('Review'), findsNWidgets(name == 'popup' ? 2 : 1));
        },
      );
    });
  }
}
