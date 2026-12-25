import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/shell/frame_banner_column.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';

/// The name of a tab in the bar of a frame below the wide class.
Finder frameTab(String name) =>
    find.descendant(of: find.byType(FrameTabs), matching: find.text(name));

/// Presses a tab, and draws until nothing changes any more.
Future<void> tapFrameTab(WidgetTester tester, String name) async {
  await tester.tap(frameTab(name));
  await tester.pumpAndSettle();
}

/// The top bar of the frame, at whichever width.
final frameTopBar = find.byWidgetPredicate(
  (widget) => widget is CompactTopBar || widget is WideTopBar,
  description: 'the top bar of the frame',
);

/// The upper edge of the banners and bars at the bottom of the frame.
double topOfFrameBottom(WidgetTester tester) =>
    tester.getTopLeft(find.byType(FrameBannerColumn)).dy;

/// Whether [page] lies on the session host, above the frame, and in no tab.
bool isAboveFrame(WidgetTester tester, Finder page) {
  final context = tester.element(page);
  final host = Navigator.of(SessionHost.sheetContext(context));
  return Navigator.of(context) == host && !ModalRoute.of(context)!.isFirst;
}
