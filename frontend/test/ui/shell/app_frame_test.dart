import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/close_top_page.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'app_frame_stage.dart';

const _phone = Size(390, 844);

void main() {
  setUpAll(loadAppFonts);

  _bellTests();
  _tabTests();
  _getInfoTests();
  _widthTests();
  _textScaleTests();
}

void _bellTests() {
  testWidgets('the bell is in the first line of a page that starts at the top '
      'of the window, or at the right end of the top bar above the page', (
    tester,
  ) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester);
    void expectInPage() {
      expect(stage.placeOf('page').top, 0);
      expect(stage.placeOf('bell').topRight, const Offset(390, 0));
      expect(named('settings'), findsNothing);
    }

    await stage.show();
    expectInPage();

    stage.showsTopBar = true;
    await stage.show();
    expect(named('bell'), findsOneWidget);
    final bell = stage.placeOf('bell');
    expect(bell.bottom, lessThanOrEqualTo(stage.placeOf('page').top));
    expect(bell.right, inInclusiveRange(390 - 24, 390));
    expect(stage.placeOf('settings').right, lessThanOrEqualTo(bell.left));
    expect(await stage.press('bell'), ['bell']);
    expect(await stage.press('settings'), ['settings']);

    stage.showsTopBar = false;
    await stage.show();
    expectInPage();
    expect(stage.pagesMade, 1, reason: 'the page stays when the bar goes');
  });
}

/// The tabs that are marked, or the links of a wide window.
List<String> _marked() => [
  for (final tab in ShellTab.values)
    if (find.semantics.byLabel(tab.label).evaluate().firstOrNull case final it?
        when it.flagsCollection.isSelected == .isTrue)
      tab.label,
];

void _getInfoTests() {
  testWidgets(
    'on a phone no tab is marked while Get info is the page in front, '
    'and its tab is again after Back; a wide window marks it all along',
    (tester) async {
      const getInfo = OpenGetInfo(AlbumScope(albumId: 7, artistId: 3));
      for (final (window, during) in const [
        (_phone, <String>[]),
        (Size(1280, 800), ['Library']),
      ]) {
        setWindow(tester, window);
        final stage = FrameStage(tester)..tab = .library;
        await stage.show();
        for (final (step, go, marked) in <_Step>[
          ('another page', (to) => to.open(const OpenDownloads()), ['Library']),
          ('Get info', (to) => to.open(getInfo), during),
          (
            'a page above it',
            (to) => to.open(const OpenDownloads()),
            ['Library'],
          ),
          ('back to it', (_) => closeTopPage(stage.container), during),
          ('another tab', (to) => to.selectTab(.home), ['Home']),
          ('its tab again', (to) => to.selectTab(.library), during),
          ('back from it', (_) => closeTopPage(stage.container), ['Library']),
        ]) {
          go(stage.navigation);
          await tester.pumpAndSettle();
          expect(_marked(), marked, reason: '$step, $window');
        }
      }
    },
  );
}

/// What is done, how, and what is marked after it.
typedef _Step = (String, void Function(NavigationCommands), List<String>);

void _tabTests() {
  for (final (count, queue) in [
    (null, 'Queue'),
    (0, 'Queue'),
    (7, 'Queue 7'),
  ]) {
    testWidgets('with a queue of $count a screen reader finds each tab once, '
        'as a button with its words, and the shown one selected', (
      tester,
    ) async {
      setWindow(tester, _phone);
      final stage = FrameStage(tester)..queueCount = count;
      final labels = ['Home', 'Library', 'Search', queue];

      for (final shown in ShellTab.values) {
        stage.tab = shown;
        await stage.show();

        final spoken = spokenLabels(tester);
        expect(spoken.sublist(spoken.indexOf('pause') + 1), labels);
        expect(find.text(queue), findsOneWidget);
        for (final (index, label) in labels.indexed) {
          expect(
            spokenNode(label),
            isSemantics(
              isButton: true,
              isSelected: index == shown.index,
              hasTapAction: true,
            ),
            reason: '$label while ${shown.name} is shown',
          );
        }
      }
    });
  }

  testWidgets('no tab is selected while Settings is open on the shown one', (
    tester,
  ) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester);
    await stage.show();
    List<String> selected() => [
      for (final tab in ShellTab.values)
        if (spokenNode(tab.label).flagsCollection.isSelected == .isTrue)
          tab.label,
    ];
    expect(selected(), ['Home']);

    stage.navigation.open(const OpenSettings());
    await tester.pumpAndSettle();
    expect(selected(), isEmpty);

    stage.tab = .library;
    await tester.pumpAndSettle();
    expect(selected(), ['Library']);
  });

  testWidgets('a tab takes a press in all of its quarter of the width, also '
      'the shown one', (tester) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester)..tab = .library;
    await stage.show();

    for (final (tab, left) in [
      (ShellTab.home, 0.0),
      (ShellTab.library, 97.5),
      (ShellTab.search, 195.0),
      (ShellTab.queue, 292.5),
    ]) {
      final target = Rect.fromLTWH(left, 788, 97.5, 44).deflate(1);
      for (final corner in [target.topLeft, target.bottomRight]) {
        expect(await stage.pressAt(corner), ['tab ${tab.name}']);
      }
    }
  });

  testWidgets('the number of a very long queue stays in its tab, on one line', (
    tester,
  ) async {
    setWindow(tester, _phone);
    setTextScale(tester, 1.3);
    final stage = FrameStage(tester)..queueCount = 48000;
    await stage.show();

    expect(tester.takeException(), isNull);
    final name = tester.getRect(find.textContaining('Queue'));
    expect(name.left, greaterThanOrEqualTo(292.4));
    expect(name.right, lessThanOrEqualTo(390.1));
    expect(
      name.height,
      lessThanOrEqualTo(tester.getSize(find.text('Home')).height + 0.1),
    );
    expect(spokenLabels(tester).last, 'Queue 48000');
  });
}

void _widthTests() {
  testWidgets('a narrow part of a page has the layout of the width of the '
      'frame, and a new width does not make the page anew', (tester) async {
    final stage = FrameStage(tester);

    for (final (width, atLeastMedium, atLeastWide) in [
      (390.0, false, false),
      (700.0, true, false),
      (1280.0, true, true),
    ]) {
      setWindow(tester, Size(width, 800));
      await stage.show();

      final layout = stage.layoutInPage;
      expect(layout.atLeast(.medium), atLeastMedium, reason: '$width');
      expect(layout.atLeast(.wide), atLeastWide, reason: '$width');
    }
    expect(stage.pagesMade, 1);
  });
}

void _textScaleTests() {
  testWidgets('at a text scale of 200% all that stands in a bar of the frame '
      'has 130%, and the page has 200%', (tester) async {
    setWindow(tester, _phone);
    setTextScale(tester, 2);
    final stage = FrameStage(tester, banners: [40])..showsTopBar = true;

    await stage.show();
    stage.selectBar.value = 60;
    await tester.pumpAndSettle();

    expect(stage.textSizes, {
      for (final name in [
        'bell',
        'settings',
        'dismiss 0',
        'track',
        'pause',
        'add',
      ])
        name: closeTo(13, 1e-9),
      'page': 20.0,
      'play': 20.0,
    });
  });
}
