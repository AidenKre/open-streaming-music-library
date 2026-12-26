import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';

import '../../../helpers/app_fonts.dart';
import 'settings_page_stage.dart';

/// Where a press on the name of a section leads, and what is marked after it.
void main() {
  setUpAll(loadAppFonts);

  _searchTests();
  _glideTests();
  _layoutTests();
  _stripTests();
  _lowWindowTests();
}

/// High enough that every section but the last ones can come up to the top.
final _longList = linksIn(sectionsWithoutServer, count: 14);

/// The same with one row of Server & account.
final _longListWithServer = SettingsState(
  searchText: '',
  sections: [..._longList.sections, ..._server.sections],
  serverRows: _server.serverRows,
);

final _server = linksIn(const [.serverAndAccount], count: 1);

void _searchTests() {
  testWidgets('with motion a press on a name during a search ends the search '
      'and goes there, for a section of either column', (tester) async {
    for (final section in const [
      SettingsSection.home,
      SettingsSection.syncAndStorage,
    ]) {
      final commands = await showSettings(
        tester,
        _longList,
        window: wideWindow,
        motion: true,
      );
      final top = headingTop(tester, .playback);
      settingsScroll(tester).jumpTo(90);
      await tester.pumpAndSettle();
      await changeSettings(tester, settingsState(const {}, searchText: 'echo'));

      await pressSection(tester, section);
      expect(commands.calls, ['search ""']);
      await changeSettings(tester, _longList);
      expect(headingTop(tester, section), closeTo(top, 1));
      expect(markedSections(tester), [section.title]);
    }
  });
}

/// Presses the name of [section] and lets 50 ms go by, a part of the way there.
Future<void> _pressBriefly(
  WidgetTester tester,
  SettingsSection section,
  PointerDeviceKind kind,
) async {
  await tester.tap(sectionName(section), kind: kind, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _scrollToTop(WidgetTester tester) async {
  settingsScroll(tester).jumpTo(0);
  await tester.pumpAndSettle();
}

void _glideTests() {
  for (final kind in const [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('a press by ${kind.name} on another name stops the glide, and '
        'the mark follows the scrolling again', (tester) async {
      await showSettings(
        tester,
        _longListWithServer,
        window: wideWindow,
        motion: true,
      );
      final scroll = settingsScroll(tester);
      await _pressBriefly(tester, .about, kind);
      final onTheWay = scroll.pixels;
      expect(onTheWay, inExclusiveRange(0, scroll.maxScrollExtent - 1));
      expect(markedSections(tester), ['About']);

      // Its rows stand in the column of the names, so the page stays.
      await tester.tap(
        sectionName(.serverAndAccount),
        kind: kind,
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(scroll.pixels, onTheWay);
      expect(markedSections(tester), ['Server & account']);

      await _scrollToTop(tester);
      expect(markedSections(tester), ['Playback']);

      await _pressBriefly(tester, .about, kind);
      await _pressBriefly(tester, .home, kind);
      expect(scroll.pixels, isNot(closeTo(scroll.maxScrollExtent, 1)));
      expect(markedSections(tester), ['Home']);
      await tester.pumpAndSettle();
      expect(markedSections(tester), ['Home']);
      await _scrollToTop(tester);
      expect(markedSections(tester), ['Playback']);
    });
  }
}

/// The size of the window from the next frame on.
Future<void> _resize(WidgetTester tester, Size window) async {
  tester.view.physicalSize = window;
  await tester.pumpAndSettle();
}

void _layoutTests() {
  testWidgets('in another layout the section at the top is marked, not the one '
      'that was pressed before', (tester) async {
    for (final section in const [
      SettingsSection.appearance,
      SettingsSection.serverAndAccount,
    ]) {
      await showSettings(tester, _longListWithServer, window: wideWindow);
      // Its name is in view, so nothing scrolls before the press.
      await tester.tap(sectionName(section), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(markedSections(tester), [section.title]);

      await _resize(tester, const Size(1100, 800));
      expect(settingsScroll(tester).pixels, 0);
      expect(markedSections(tester), ['Playback']);
    }

    // Also when the page still glides to the section that was pressed.
    await showSettings(tester, _longList, window: wideWindow, motion: true);
    await _pressBriefly(tester, .about, .mouse);
    await _resize(tester, const Size(1100, 800));
    await _scrollToTop(tester);
    expect(markedSections(tester), ['Playback']);
  });
}

/// The section whose name is drawn at [x] pixels from the left edge.
SettingsSection _nameAt(WidgetTester tester, double x) =>
    SettingsSection.values.singleWhere((section) {
      final name = tester.getRect(sectionName(section));
      return name.left < x && x < name.right;
    });

void _stripTests() {
  testWidgets('on a phone the strip of names takes a press and a drag up to '
      'both edges of the page', (tester) async {
    await showSettings(
      tester,
      linksIn(SettingsSection.values),
      window: compactWindow,
    );
    double nameLeft() => tester.getRect(sectionName(.home)).left;
    final y = tester.getRect(sectionName(.playback)).center.dy;
    final right = Offset(compactWindow.width - 10, y);

    final before = nameLeft();
    await tester.dragFrom(right, const Offset(-120, 0));
    await tester.pumpAndSettle();
    final afterFirst = nameLeft();
    expect(afterFirst, lessThan(before - 60));

    await tester.dragFrom(Offset(10, y), const Offset(70, 0));
    await tester.pumpAndSettle();
    expect(nameLeft(), greaterThan(afterFirst + 20));

    for (final x in [right.dx, 10.0]) {
      final section = _nameAt(tester, x);
      expect(markedSections(tester), isNot([section.title]));
      await tester.tapAt(Offset(x, y));
      await tester.pumpAndSettle();
      expect(markedSections(tester), [section.title]);
    }
  });
}

/// The word of the name of [section], which is what a pointer hits.
Finder _word(SettingsSection section) => find.descendant(
  of: sectionName(section),
  matching: find.byType(RichText),
  skipOffstage: false,
);

void _lowWindowTests() {
  // What the bars of the app leave of a 1280x600 window, and of a 1280x800 one
  // with a banner, which the frame hands on as bottom padding.
  for (final (what, window, banner) in const [
    ('a low window', Size(1280, 474), 0.0),
    ('a window with a banner', Size(1280, 674), 58.0),
  ]) {
    testWidgets('in $what the search field and the names stay, and the column '
        'scrolls by itself to the rows of Server & account', (tester) async {
      tester.view.padding = FakeViewPadding(bottom: banner);
      addTearDown(tester.view.resetPadding);
      await showSettings(
        tester,
        settingsState({
          for (final section in [
            ..._longList.sections,
            ...linksIn(const [.serverAndAccount], count: 4).sections,
          ])
            section.section: section.rows,
        }),
        window: window,
      );
      final scroll = settingsScroll(tester);

      scroll.jumpTo(900);
      await tester.pumpAndSettle();
      expect(find.byType(EditableText).hitTestable(), findsOneWidget);
      expect(_word(.playback).hitTestable(), findsOneWidget);
      await tester.tap(_word(.syncAndStorage));
      await tester.pumpAndSettle();
      expect(markedSections(tester), ['Sync & storage']);

      final stands = scroll.pixels;
      await tester.drag(_word(.home), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(find.text('serverAndAccount 4').hitTestable(), findsOneWidget);
      expect(scroll.pixels, stands);
    });
  }
}
