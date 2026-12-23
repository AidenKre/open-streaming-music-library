import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/pressable.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/close_top_page.dart';
import '../../helpers/typed_parts.dart';
import 'app_frame_stage.dart';

const _links = ['Home', 'Library', 'Search', 'Settings'];

void main() {
  setUpAll(loadAppFonts);

  _markedLinkTests();
  _pressTests();
  _lineTests();
  _textScaleTests();
}

void _markedLinkTests() {
  testWidgets('the marked link follows the navigation: the shown tab, or '
      'Settings while that page is open on it', (tester) async {
    setWindow(tester, const Size(1280, 800));
    final stage = FrameStage(tester);
    await stage.show();

    for (final (step, go, marked) in <_Step>[
      ('at first', (_) {}, 'Home'),
      ('another tab', (to) => to.selectTab(.library), 'Library'),
      ('a page', (to) => to.open(const OpenDownloads()), 'Library'),
      ('Settings', (to) => to.open(const OpenSettings()), 'Settings'),
      ('above it', (to) => to.open(const OpenSyncDiagnostics()), 'Settings'),
      ('a tab without it', (to) => to.selectTab(.search), 'Search'),
      ('its tab again', (to) => to.selectTab(.library), 'Settings'),
      ('back to it', (_) => closeTopPage(stage.container), 'Settings'),
      ('back from it', (_) => closeTopPage(stage.container), 'Library'),
    ]) {
      go(stage.navigation);
      await tester.pumpAndSettle();

      for (final link in _links) {
        expect(
          spokenNode(link),
          isSemantics(
            isButton: true,
            isSelected: link == marked,
            hasTapAction: true,
          ),
          reason: '$link, $step',
        );
      }
    }
  });
}

/// What is done, how, and the link that is marked after it.
typedef _Step = (String, void Function(NavigationCommands), String);

void _pressTests() {
  testWidgets('a press on a link of a tab is told, also of the shown one; one '
      'on Settings opens its page through the effects queue, but not above '
      'itself', (tester) async {
    setWindow(tester, const Size(1280, 800));
    final stage = FrameStage(tester);
    await stage.show();
    Future<List<String>> press(String link) =>
        stage.pressAt(tester.getCenter(find.text(link)));

    expect(await press('Home'), ['tab home']);
    expect(await press('Library'), ['tab library']);
    expect(await press('Search'), ['tab search']);
    expect(stage.effects, isEmpty);

    const opened = DestinationEffect(OpenSettings());
    expect(await press('Settings'), isEmpty);
    expect(stage.effects, [opened]);
    expect(stage.tab, ShellTab.home);

    stage.navigation.open(const OpenSettings());
    await tester.pumpAndSettle();
    await press('Settings');
    expect(stage.effects, [opened], reason: 'the page is on top already');

    stage.navigation.open(const OpenSyncDiagnostics());
    await tester.pumpAndSettle();
    await press('Settings');
    expect(stage.effects, [opened, opened]);
    expect(await press('Home'), ['tab home']);
  });
}

void _lineTests() {
  testWidgets('at 1000 pixels the mark, the links, the bell and the places for '
      'Shuffle library and the connection stand whole in one line, and a '
      'screen reader reads them in that order', (tester) async {
    setWindow(tester, const Size(1000, 800));
    final stage = FrameStage(tester)
      ..actions = []
      ..bellWidth = 84;
    await stage.show();

    _expectLine(tester, stage, ['bell', 'shuffle', 'connection']);
    expect(spokenLabels(tester).take(8), [
      'The North Radio',
      ..._links,
      'bell',
      'shuffle',
      'connection',
    ]);
  });

  testWidgets('at 1000 pixels and a text scale of 130% the mark, the links, '
      'three actions and the bell stand whole in one line, and what does not '
      'fit beside them is left out', (tester) async {
    setWindow(tester, const Size(1000, 800));
    setTextScale(tester, 1.3);
    final stage = FrameStage(tester)
      ..actions = ['downloads', 'uploads', 'settings']
      ..bellWidth = 110;
    await stage.show();

    _expectLine(tester, stage, ['downloads', 'uploads', 'settings', 'bell']);
    final spoken = spokenLabels(tester);
    for (final leftOut in ['shuffle', 'connection']) {
      expect(stage.canPress(leftOut), isFalse, reason: leftOut);
      expect(spoken, isNot(contains(leftOut)));
    }
  });
}

/// Expects the whole mark, the links and then [places] from left to right, all
/// of them on one height, above the page and in the window.
void _expectLine(WidgetTester tester, FrameStage stage, List<String> places) {
  expect(tester.takeException(), isNull);
  final scale = MediaQuery.textScalerOf(
    tester.element(find.byType(AppMark)),
  ).scale(1);
  final mark = tester.getRect(find.byType(AppMark));
  expect(mark.width, closeTo(scale == 1 ? 107.4 : 139.7, 0.1));

  final parts = [
    ('the mark', mark),
    for (final link in _links)
      (
        link,
        tester.getRect(
          find.ancestor(of: find.text(link), matching: find.byType(Pressable)),
        ),
      ),
    for (final name in places) (name, stage.placeOf(name)),
  ];
  for (final (index, (name, place)) in parts.indexed) {
    final before = index == 0 ? 0 : parts[index - 1].$2.right;
    expect(place.left, greaterThanOrEqualTo(before), reason: name);
    expect(place.top, greaterThanOrEqualTo(0), reason: name);
    expect(place.center.dy, closeTo(mark.center.dy, 3), reason: name);
    expect(place.bottom, lessThanOrEqualTo(stage.placeOf('page').top));
    if (_links.contains(name)) {
      expect(place.height, greaterThanOrEqualTo(44), reason: name);
      final word = tester.getSize(find.text(name));
      // Eight characters of the link's type are 76 pixels wide.
      expect(word.width, closeTo(9.5 * name.length * scale, 1.5));
    }
  }
  expect(parts.last.$2.right, lessThanOrEqualTo(1000));
  expect(stage.placeOf('bell').width, stage.bellWidth);
}

void _textScaleTests() {
  testWidgets('at a text scale of 200% all that stands in a bar of a wide '
      'frame has 130%, and the page has 200%', (tester) async {
    setWindow(tester, const Size(1280, 800));
    setTextScale(tester, 2);
    final stage = FrameStage(tester, banners: [40]);
    await stage.show();
    stage.selectBar.value = 60;
    await tester.pumpAndSettle();

    for (final name in [
      'bell',
      'settings',
      'dismiss 0',
      'track',
      'pause',
      'add',
    ]) {
      expect(stage.textSizes[name], closeTo(13, 1e-9), reason: name);
    }
    expect(stage.textSizes['page'], 20);
  });
}
