import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/shell/tab_navigators.dart';

import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import '../design/buttons.dart' show buttonNamed;
import 'app_frame_stage.dart' show setWindow;
import 'signed_in_stage.dart';

late SignedInStage _stage;

const _album = OpenAlbum(AlbumScope(artistId: 2, albumId: 20));

/// Wide, without room for the queue beside a page.
const _narrowWideWindow = Size(1000, 800);

/// The queue docked beside the pages of the signed-in frame.
void main() {
  _stage = SignedInStage();
  _toggleTests();
  _destinationTests();
  _widthTests();
  _coveredTests();
}

final _panel = find.byType(QueueDockedPanel);
final _player = find.byType(PlayerPage);
final _nothingPlaying = find.byWidgetPredicate(
  (widget) => widget is Display && widget.text == nothingPlayingTitle,
);

double _pageWidth(WidgetTester tester) =>
    tester.getSize(find.byType(TabNavigators)).width;

// The line of what plays may move for ever, so nothing waits for it to rest.

Future<void> _press(WidgetTester tester, String name) async {
  await tester.tap(buttonNamed(name));
  await drawMotion(tester);
}

Future<void> _resize(WidgetTester tester, Size size) async {
  setWindow(tester, size);
  await drawMotion(tester);
}

Future<void> _openQueue(WidgetTester tester) async {
  effectsOf(tester).open(const OpenQueue());
  await drawMotion(tester);
}

/// Leaves the page of the player.
Future<void> _closePlayer(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await drawMotion(tester);
  await drawMotion(tester);
  expect(_player, findsNothing);
}

void _toggleTests() {
  testWidgets('the docked queue is closed at first; Queue opens and closes it, '
      'and Hide closes it', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    void expectOpen({required bool isOpen, required String after}) {
      expect(_panel, isOpen ? findsOneWidget : findsNothing, reason: after);
      expect(_pageWidth(tester), isOpen ? 866 : 1280, reason: after);
      expect(_player, findsNothing, reason: after);
    }

    expectOpen(isOpen: false, after: 'the start');
    for (final (name, isOpen) in [
      ('Queue', true),
      ('Queue', false),
      ('Queue', true),
      ('Hide', false),
      ('Queue', true),
    ]) {
      await _press(tester, name);
      expectOpen(isOpen: isOpen, after: name);
    }
    await teardownTree(tester);
  });
}

void _destinationTests() {
  testWidgets('in a wide window the queue from the effects queue opens the '
      'panel, leaves an open one, and changes neither the tab nor its pages', (
    tester,
  ) async {
    await _stage.show(tester, size: desktopWindow);
    navigationOf(tester).open(_album, tab: ShellTab.library);
    await drawMotion(tester);
    final before = navigationStateOf(tester);
    final page = tester.element(find.byType(AlbumPage));

    for (final time in ['first', 'second']) {
      await _openQueue(tester);
      expect(_panel, findsOneWidget, reason: time);
      expect(navigationStateOf(tester).tab, ShellTab.library, reason: time);
      expect(navigationStateOf(tester).stacks, before.stacks, reason: time);
      expect(tester.element(find.byType(AlbumPage)), same(page), reason: time);
    }
    await teardownTree(tester);
  });

  testWidgets('the queue from the effects queue is not left under a page that '
      'covers the frame', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    effectsOf(tester).open(const OpenSettings());
    await drawMotion(tester);
    expect(find.byType(SettingsPage), findsOneWidget);

    await _openQueue(tester);
    expect(find.byType(SettingsPage), findsNothing);
    expect(_panel.hitTestable(), findsOneWidget);
    await teardownTree(tester);
  });
}

void _widthTests() {
  testWidgets('a window that is wide again has the queue as it was, open or '
      'closed', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    for (final isOpen in [true, false]) {
      await _press(tester, 'Queue');
      for (final size in [phoneWindow, _narrowWideWindow]) {
        await _resize(tester, size);
        expect(_panel, findsNothing, reason: '$size');
        await _resize(tester, desktopWindow);
        expect(
          _panel,
          isOpen ? findsOneWidget : findsNothing,
          reason: 'after $size',
        );
      }
    }
    await teardownTree(tester);
  });

  testWidgets('in a wide window without room for the queue, Now playing, Queue '
      'and the queue from the effects queue open the player over the page, and '
      'leave the panel as it was', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    await _stage.play(tester);
    navigationOf(tester).open(_album, tab: ShellTab.library);
    await drawMotion(tester);
    for (final isOpen in [true, false]) {
      await _press(tester, 'Queue');
      await _resize(tester, _narrowWideWindow);
      for (final (name, open) in [
        ('Now playing', () => _press(tester, 'Now playing')),
        ('Queue', () => _press(tester, 'Queue')),
        ('OpenQueue', () => _openQueue(tester)),
      ]) {
        await open();
        expect(_player, findsOneWidget, reason: name);
        expect(scopeOf(tester).read(queueDockedProvider), isOpen, reason: name);
        await _closePlayer(tester);
        expect(navigationStateOf(tester).tab, ShellTab.library, reason: name);
        expect(navigationStateOf(tester).pages, const [_album], reason: name);
      }
      await _resize(tester, desktopWindow);
      expect(_panel, isOpen ? findsOneWidget : findsNothing);
    }
    await teardownTree(tester);
  });

  testWidgets('with nothing playing the panel says that nothing is queued, and '
      'the player in its place that nothing plays', (tester) async {
    await _stage.show(tester, size: desktopWindow);
    await _press(tester, 'Queue');
    expect(find.textContaining('Nothing queued.').hitTestable(), findsOne);

    await _resize(tester, _narrowWideWindow);
    await _press(tester, 'Queue');
    expect(_nothingPlaying.hitTestable(), findsOneWidget);
    expect(tester.getSize(_player).height, greaterThan(0));
    await _closePlayer(tester);
    for (final name in ['Home', 'Library', 'Search']) {
      expect(find.text(name).hitTestable(), findsWidgets, reason: name);
    }
    await teardownTree(tester);
  });

  testWidgets('a window that grows wide on the Queue tab shows Home with the '
      'panel, also when that was open before', (tester) async {
    await _stage.show(tester);
    for (final before in ['closed', 'open']) {
      await tapFrameTab(tester, 'Queue');
      await _resize(tester, desktopWindow);
      expect(navigationStateOf(tester).tab, ShellTab.home, reason: before);
      expect(_panel, findsOneWidget, reason: before);
      expect(_player, findsNothing, reason: before);
      await _resize(tester, phoneWindow);
    }
    await teardownTree(tester);
  });
}

/// A resize asks for nothing above the frame to be closed.
void _coveredTests() {
  testWidgets('a window that grows wide with the player open on the Queue tab '
      'has it on Home, as any page there, with the panel closed as it was', (
    tester,
  ) async {
    await _stage.show(tester);
    await _stage.play(tester);
    await tapFrameTab(tester, 'Queue');
    effectsOf(tester).open(const OpenPlayer());
    await drawMotion(tester);

    await _resize(tester, desktopWindow);
    // A player that was closed has left the tree by now.
    await drawMotion(tester);
    expect(_player, findsOneWidget);
    expect(navigationStateOf(tester).tab, ShellTab.home);
    await _closePlayer(tester);
    expect(_panel, findsNothing);
    expect(scopeOf(tester).read(queueDockedProvider), isFalse);
    await teardownTree(tester);
  });

  testWidgets('a window that grows wide on the Queue tab without room for the '
      'panel opens the player, but no second one over it', (tester) async {
    await _stage.show(tester);
    await _stage.play(tester);
    for (final isOpen in [false, true]) {
      await tapFrameTab(tester, 'Queue');
      if (isOpen) effectsOf(tester).open(const OpenPlayer());
      await drawMotion(tester);

      await _resize(tester, _narrowWideWindow);
      expect(_player, findsOneWidget, reason: 'player open before: $isOpen');
      await _closePlayer(tester);
      await _resize(tester, phoneWindow);
    }
    await teardownTree(tester);
  });

  testWidgets('a window that grows wide on the Queue tab under a dialog over '
      'the app leaves it open and unanswered', (tester) async {
    await _stage.show(tester);
    await tapFrameTab(tester, 'Queue');
    final answers = <bool?>[];
    unawaited(
      showDialog<bool>(
        context: tester.element(find.byType(TabNavigators)),
        builder: (_) => const AlertDialog(title: Text('Delete?')),
      ).then(answers.add),
    );
    await drawMotion(tester);

    await _resize(tester, desktopWindow);
    await drawMotion(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(answers, isEmpty);
    expect(_panel, findsOneWidget);
    await teardownTree(tester);
  });
}
