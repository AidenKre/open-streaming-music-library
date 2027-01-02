import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/design/name_link.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/shell/frame_tabs.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';

import '../../helpers/pump_app.dart';
import '../../ui/design/buttons.dart' show buttonNamed;
import '../../ui/shell/signed_in_stage.dart';
import 'view/player_stage.dart' show playerSection;

late SignedInStage _stage;

/// The page of the player as a page of the signed-in app.
void main() {
  _stage = SignedInStage();
  _wayBackTests();
  _stackTests();
  _barsTests();
  _dockedQueueTests();
  _markTests();
}

const _album = OpenAlbum(AlbumScope(artistId: 3, albumId: 30));
const _otherAlbum = OpenAlbum(AlbumScope(artistId: 1, albumId: 10));

final _player = find.byType(PlayerPage);
final _panel = find.byType(QueueDockedPanel);

Future<void> _open(WidgetTester tester, Destination destination) async {
  effectsOf(tester).open(destination);
  await drawMotion(tester);
}

Future<void> _press(WidgetTester tester, String name) async {
  await tester.tap(buttonNamed(name).hitTestable());
  await drawMotion(tester);
}

/// Every way in which a user leaves the page.
final _waysBack = <String, Future<void> Function(WidgetTester tester)>{
  'Close': (tester) => tester.tap(buttonNamed('Close').hitTestable()),
  'the system': (tester) => tester.binding.handlePopRoute(),
  'Escape': (tester) => tester.sendKeyEvent(LogicalKeyboardKey.escape),
};

void _wayBackTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width.round()} px Close, the back of the system and '
        'Escape each return to the page and the offset before', (tester) async {
      await _stage.addLongAlbum();
      await _stage.show(tester, size: size);
      await _stage.play(tester);
      navigationOf(tester).open(_album, tab: ShellTab.library);
      await tester.pumpAndSettle();
      final song = find.text('Long Song 5').hitTestable();
      await tester.drag(find.byType(AlbumPage), const Offset(0, -300));
      await tester.pumpAndSettle();
      final place = tester.getTopLeft(song);

      for (final MapEntry(key: way, value: leave) in _waysBack.entries) {
        await _open(tester, const OpenPlayer());
        expect(_player.hitTestable(), findsOneWidget, reason: way);
        expect(song, findsNothing, reason: way);

        await leave(tester);
        await drawMotion(tester);
        expect(_player, findsNothing, reason: way);
        expect(tester.getTopLeft(song), place, reason: way);
        expect(navigationStateOf(tester).tab, ShellTab.library, reason: way);
        expect(navigationStateOf(tester).pages, const [_album], reason: way);
      }
      await teardownTree(tester);
    });
  }
}

void _stackTests() {
  testWidgets('the player opens once however often it is asked for, and again '
      'over an album that was opened over it', (tester) async {
    await _stage.show(tester);
    await _stage.play(tester);
    await _open(tester, const OpenPlayer());
    await _open(tester, const OpenPlayer());
    expect(navigationStateOf(tester).pages, const [OpenPlayer()]);

    await _open(tester, _otherAlbum);
    await _open(tester, const OpenPlayer());
    expect(navigationStateOf(tester).pages, const [
      OpenPlayer(),
      _otherAlbum,
      OpenPlayer(),
    ]);
    expect(_player.hitTestable(), findsOneWidget);
    await _press(tester, 'Close');
    expect(find.byType(AlbumPage).hitTestable(), findsOneWidget);
    await _press(tester, 'Back');
    expect(_player.hitTestable(), findsOneWidget);
    await _press(tester, 'Close');
    expect(navigationStateOf(tester).pages, isEmpty);
    await teardownTree(tester);
  });
}

void _barsTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width.round()} px the player at the bottom of the '
        'frame is gone while the page is shown and back after it', (
      tester,
    ) async {
      final isPhone = size == phoneWindow;
      await _stage.show(tester, size: size);
      await _stage.play(tester);
      expect(playerSection.hitTestable(), findsOneWidget);

      await _open(tester, const OpenPlayer());
      expect(playerSection.hitTestable(), findsNothing);
      if (!isPhone) expect(buttonNamed('Queue').hitTestable(), findsNothing);
      expect(
        find.byType(isPhone ? FrameTabs : WideTopBar).hitTestable(),
        findsOneWidget,
      );
      expect(tester.getRect(_player).bottom, isPhone ? lessThan(844) : 800);

      await _press(tester, 'Close');
      expect(playerSection.hitTestable(), findsOneWidget);
      await teardownTree(tester);
    });
  }
}

void _dockedQueueTests() {
  for (final isOpen in [true, false]) {
    testWidgets('the docked queue, ${isOpen ? 'open' : 'closed'} before the '
        'player opens, is hidden meanwhile and then as before, and its flag '
        'never changes', (tester) async {
      await _stage.show(tester, size: desktopWindow);
      await _stage.play(tester);
      if (isOpen) await _press(tester, 'Queue');
      final flags = <bool>[];
      scopeOf(tester).listen(
        queueDockedProvider,
        (_, now) => flags.add(now),
        fireImmediately: true,
      );

      await _open(tester, const OpenPlayer());
      expect(_panel, findsNothing);
      expect(tester.getSize(_player).width, 1280);
      // Its queue is in sight already.
      await _open(tester, const OpenQueue());
      expect(_player.hitTestable(), findsOneWidget);
      expect(navigationStateOf(tester).pages, const [OpenPlayer()]);

      await _press(tester, 'Close');
      expect(_panel, isOpen ? findsOneWidget : findsNothing);
      expect(flags, [isOpen]);
      await teardownTree(tester);
    });
  }
}

/// The links of the wide top bar that are marked.
List<String> _markedLinks(WidgetTester tester) => [
  for (final link in tester.widgetList<NameLink>(
    find.descendant(
      of: find.byType(WideTopBar),
      matching: find.byType(NameLink),
    ),
  ))
    if (link.isMarked) link.name,
];

void _markTests() {
  testWidgets("the wide top bar says 'Now playing' after its links, and marks "
      'none, only while the player is the page on top', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    await _stage.play(tester);
    Finder inTopBar(Type part) => find.descendant(
      of: find.byType(WideTopBar),
      matching: find.byType(part),
    );
    final mark = inTopBar(SpacedCapitals);
    final bars = inTopBar(PlayingBars);
    expect(mark, findsNothing);

    await _open(tester, const OpenPlayer());
    expect(_markedLinks(tester), isEmpty);
    expect(tester.widget<SpacedCapitals>(mark).text, 'Now playing');
    final settings = find.widgetWithText(NameLink, 'Settings');
    expect(
      tester.getTopLeft(mark).dx,
      greaterThan(tester.getTopRight(settings).dx),
    );
    // What is paused does not move.
    expect(bars, findsNothing);
    _stage.harness.audio.showPlaying(
      await _stage.song(tester, 'd1'),
      following: 2,
    );
    await drawMotion(tester);
    expect(bars, findsOneWidget);

    await _open(tester, _otherAlbum);
    expect(_markedLinks(tester), ['Home']);
    expect(mark, findsNothing);
    await teardownTree(tester);
  });
}
