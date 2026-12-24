import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/shell_chrome.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// The bar that a page puts in the place of the mini player, in the frame as
/// the app has it.
void main() {
  _stage = SignedInStage();
  _sameFrameTests();
  _tabTests();
  _coverTests();
  _lowWindowTests();
}

/// A press on it gives its bar, and the next one takes that back.
class _SelectPage extends StatefulWidget {
  const _SelectPage(this.name);

  final String name;

  @override
  State<_SelectPage> createState() => _SelectPageState();
}

class _SelectPageState extends State<_SelectPage> {
  bool _isSelecting = false;

  @override
  Widget build(BuildContext context) => PageBottomSlot(
    slot: _isSelecting
        ? SizedBox(height: 60, child: Text('bar of ${widget.name}'))
        : null,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => setState(() => _isSelecting = !_isSelecting),
      child: Center(child: Text(widget.name)),
    ),
  );
}

/// The page of each album is a [_SelectPage] with the name 'page' and its id.
Future<void> _show(WidgetTester tester, {Size size = phoneWindow}) =>
    _stage.show(
      tester,
      size: size,
      overrides: [
        destinationSwitchProvider.overrideWithValue(
          (destination) => switch (destination) {
            OpenAlbum(:final album) => OpensPage(
              _SelectPage('page ${album.albumId}'),
            ),
            _ => answerTo(destination),
          },
        ),
      ],
    );

Future<void> _open(WidgetTester tester, int page, ShellTab tab) async {
  navigationOf(tester).open(albumDestination(page), tab: tab);
  await tester.pumpAndSettle();
}

/// Expects the bar of [page] at the bottom, or the mini player where it is
/// null.
void _expectBarOf(WidgetTester tester, int? page) {
  final bars = [
    for (final text in tester.widgetList<Text>(find.textContaining('bar of')))
      text.data,
  ];
  expect(bars, [if (page != null) 'bar of page $page']);
  expect(
    find.byType(MiniPlayerSection),
    page == null ? findsOneWidget : findsNothing,
  );
}

void _sameFrameTests() {
  testWidgets('a page gives its bar and takes it back in the frame in which it '
      'is pressed, without an error', (tester) async {
    await _show(tester);
    await _open(tester, 7, ShellTab.library);
    _expectBarOf(tester, null);

    for (final shown in [7, null]) {
      await tester.tap(find.text('page 7'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      _expectBarOf(tester, shown);
    }
    await teardownTree(tester);
  });
}

void _tabTests() {
  testWidgets('the bar of a page in Library is gone in Home and back on '
      'return, and with one in both each tab shows its own', (tester) async {
    await _show(tester);
    await _open(tester, 7, ShellTab.library);
    await tester.tap(find.text('page 7'));
    await tester.pumpAndSettle();

    await tapFrameTab(tester, 'Home');
    _expectBarOf(tester, null);
    await tapFrameTab(tester, 'Library');
    _expectBarOf(tester, 7);

    await _open(tester, 3, ShellTab.home);
    await tester.tap(find.text('page 3'));
    await tester.pumpAndSettle();
    _expectBarOf(tester, 3);
    await tapFrameTab(tester, 'Library');
    _expectBarOf(tester, 7);
    await tapFrameTab(tester, 'Home');
    _expectBarOf(tester, 3);
    await tapFrameTab(tester, 'Search');
    _expectBarOf(tester, null);
    await teardownTree(tester);
  });
}

void _coverTests() {
  testWidgets('a page without a bar shows the mini player over one with a bar, '
      'and a panel over that one leaves its bar', (tester) async {
    await _show(tester);
    await _open(tester, 7, ShellTab.library);
    await tester.tap(find.text('page 7'));
    await tester.pumpAndSettle();

    await _open(tester, 3, ShellTab.library);
    _expectBarOf(tester, null);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    _expectBarOf(tester, 7);

    unawaited(
      showPanel<void>(
        tester.element(find.text('page 7')),
        builder: (_) => const Text('a panel'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('a panel').hitTestable(), findsOneWidget);
    _expectBarOf(tester, 7);
    await teardownTree(tester);
  });
}

void _lowWindowTests() {
  testWidgets('where the bar leaves a page too little room, the page is told '
      'how much of its end is cut off', (tester) async {
    await _show(tester, size: const Size(390, 320));
    await _open(tester, 7, ShellTab.library);
    double toldEnd() =>
        ShellChromeInsets.of(tester.element(find.text('page 7'))).bottom;
    // Of 320 pixels the tabs and the mini player take 56 each and the bar takes
    // 60; a page is at least 240 high.
    expect(toldEnd(), 32);

    await tester.tap(find.text('page 7'));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(_SelectPage)).height, 240);
    expect(toldEnd(), 36);

    await tester.tap(find.text('page 7'));
    await tester.pumpAndSettle();
    expect(toldEnd(), 32);
    await teardownTree(tester);
  });
}
