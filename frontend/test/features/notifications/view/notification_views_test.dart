import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/notifications/notifications.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/ui/design/dismiss_button.dart';
import 'package:frontend/ui/design/more_notices_row.dart';
import 'package:frontend/ui/design/progress_bar.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/reduced_motion.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../fake_notifications.dart';

void main() {
  setUpAll(loadAppFonts);

  _bellTests();
  _bannerTests();
  _sheetTests();
}

Future<void> _show(
  WidgetTester tester,
  Widget child,
  List<Override> overrides,
) async {
  reduceMotion(tester);
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: osmlApp(.dark, Align(alignment: .bottomCenter, child: child)),
    ),
  );
}

void _bellTests() {
  testWidgets('the bell shows no number at zero items, and is pressed like the '
      'one with a number', (tester) async {
    final semantics = tester.ensureSemantics();
    for (final (rows, spoken) in [
      (0, 'Notifications'),
      (1, '1 notification'),
      (12, '12 notifications'),
    ]) {
      final commands = FakeNotificationsCommands();
      await _show(
        tester,
        const BellSection(),
        notificationFakes(
          commands,
          rows: [for (var i = 0; i < rows; i++) notificationRow('$i', 'Item')],
        ),
      );
      expect(
        find.textContaining(RegExp('[0-9]')),
        rows == 0 ? findsNothing : findsOneWidget,
        reason: '$rows',
      );
      await tester.tap(find.bySemanticsLabel(spoken));
      expect(commands.calls, ['open pop-up'], reason: '$rows');
      await tester.pumpWidget(const SizedBox());
    }
    semantics.dispose();
  });
}

final _offline = notificationRow(
  'offline',
  'Offline',
  severity: .warning,
  detail: 'Only downloads play',
);

void _bannerTests() {
  testWidgets('a tap on the banner or on the row below it opens the pop-up, '
      'and each x closes only what it stands on', (tester) async {
    final commands = FakeNotificationsCommands();
    await _show(
      tester,
      const BannerRegion(),
      notificationFakes(
        commands,
        banner: _offline,
        moreBanners: [notificationRow('a', 'A'), notificationRow('b', 'B')],
      ),
    );

    await tester.tap(find.text('Offline'));
    await tester.tap(find.byType(MoreNoticesRow));
    await tester.tap(find.byType(DismissButton).first);
    await tester.tap(find.byType(DismissButton).last);

    expect(commands.calls, [
      'open pop-up',
      'open pop-up',
      'dismiss offline',
      'dismiss more',
    ]);
    expect(tester.widget<MoreNoticesRow>(find.byType(MoreNoticesRow)).count, 2);
  });

  testWidgets('a banner of a job has its bar, one without others has no row, '
      'and without a banner there is nothing', (tester) async {
    await _show(
      tester,
      const BannerRegion(),
      notificationFakes(
        FakeNotificationsCommands(),
        banner: notificationRow('u', 'Uploading', progress: 0.4),
      ),
    );
    expect(tester.widget<ProgressBar>(find.byType(ProgressBar)).value, 0.4);
    expect(find.byType(MoreNoticesRow), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await _show(
      tester,
      const BannerRegion(),
      notificationFakes(FakeNotificationsCommands(), rows: [_offline]),
    );
    expect(tester.getSize(find.byType(BannerRegion)).height, 0);
  });
}

final _sheetRows = [
  notificationRow('failed', '1 download failed', severity: .error),
  notificationRow('waiting', '1 edit pending', leadsSomewhere: false),
  notificationRow(
    'offline',
    'The server can be reached again',
    severity: ActivitySeverity.warning,
    isOver: true,
    leadsSomewhere: false,
  ),
];

void _sheetTests() {
  testWidgets('only an item that leads somewhere has Review, which does what a '
      'tap on the item does, and Close closes', (tester) async {
    final semantics = tester.ensureSemantics();
    final commands = FakeNotificationsCommands();
    await _show(
      tester,
      const NotificationsSheet(),
      notificationFakes(commands, rows: _sheetRows),
    );

    expect(buttonNamed('Review'), findsOneWidget);
    await tester.tap(find.text('1 download failed'));
    await tester.tap(find.bySemanticsLabel('Review 1 download failed'));
    await tester.tap(find.text('1 edit pending'));
    await tester.tap(find.text('The server can be reached again'));
    await tester.tap(buttonNamed('Close'));

    expect(commands.calls, ['open failed', 'open failed', 'close']);
    expect(find.bySemanticsLabel(RegExp('^Over\n')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('without an item the pop-up says that nothing needs attention, '
      'and still closes', (tester) async {
    final commands = FakeNotificationsCommands();
    await _show(
      tester,
      const NotificationsSheet(),
      notificationFakes(commands),
    );

    expect(find.text('Nothing needs your attention'), findsOneWidget);
    await tester.tap(buttonNamed('Close'));
    expect(commands.calls, ['close']);
  });
}
