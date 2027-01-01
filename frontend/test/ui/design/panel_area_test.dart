import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  _heightTests();
  _closeTests();
  _coverTests();
  _scopeTests();
}

/// Panels of an [area] that note when they are asked to go.
class _Panels {
  final area = PanelArea();

  /// The names of the panels that were cancelled, in that order.
  final asked = <String>[];

  /// The panels that may not be left now.
  final sending = <String>{};

  OpenPanel open(
    String name, {
    bool blursPage = true,
    bool coversPlayer = false,
    VoidCallback? whenCancelled,
  }) => area.enter(
    blursPage: blursPage,
    coversPlayer: coversPlayer,
    cancel: () {
      asked.add(name);
      whenCancelled?.call();
      return !sending.contains(name);
    },
    remove: () => fail('$name is removed'),
  );

  PageCover get cover => area.pageCover.value;
}

void _heightTests() {
  test('the heights are what the frame tells, each change heard once', () {
    final area = PanelArea();
    final heard = <ClearHeights>[];
    area.clearHeights.addListener(() => heard.add(area.clearHeights.value));
    expect(area.clearHeights.value, (bar: 0.0, tabs: 0.0));

    area.setHeights(bar: 112, tabs: 56);
    area.setHeights(bar: 112, tabs: 56);
    area.setHeights(bar: 148, tabs: 56);

    expect(heard, [(bar: 112.0, tabs: 56.0), (bar: 148.0, tabs: 56.0)]);
  });

  test('while its bar is covered both heights are 0, whatever the frame '
      'tells', () {
    final area = PanelArea()..setHeights(bar: 112, tabs: 56);

    area.setBarCovered(true);
    expect(area.clearHeights.value, (bar: 0.0, tabs: 0.0));

    area.setHeights(bar: 148, tabs: 60);
    expect(area.clearHeights.value, (bar: 0.0, tabs: 0.0));

    area.setBarCovered(false);
    expect(area.clearHeights.value, (bar: 148.0, tabs: 60.0));
  });
}

void _closeTests() {
  test('close cancels the top panel first, and each panel once', () {
    final panels = _Panels();
    final sheet = panels.open('sheet');
    panels.open('dialog');

    expect(panels.area.close(), isTrue);
    expect(panels.asked, ['dialog', 'sheet']);
    expect(panels.cover, PageCover.none);

    sheet.leave();
    expect(panels.area.close(), isTrue);
    expect(panels.asked, ['dialog', 'sheet']);
  });

  test('a panel that may not be left stays, those around it go, and close '
      'answers no until it went too', () {
    final panels = _Panels()..sending.add('delete');
    panels.open('sheet');
    panels.open('delete', blursPage: false);
    panels.open('question');

    expect(panels.area.close(), isFalse);
    expect(panels.asked, ['question', 'delete', 'sheet']);
    expect(panels.cover, PageCover.sharp);

    panels.sending.clear();
    panels.asked.clear();
    expect(panels.area.close(), isTrue);
    expect(panels.asked, ['delete']);
    expect(panels.cover, PageCover.none);
  });

  test('a panel that goes with the one above it is not cancelled', () {
    final panels = _Panels();
    panels.open('page menu');
    final sheet = panels.open('sheet');
    late final OpenPanel dialog;
    dialog = panels.open(
      'dialog',
      whenCancelled: () {
        dialog.leave();
        sheet.leave();
      },
    );

    expect(panels.area.close(), isTrue);
    expect(panels.asked, ['dialog', 'page menu']);
  });

  test('a panel whose cancel closes the area again is asked once', () {
    final panels = _Panels();
    panels.open('sheet');
    panels.open('question', whenCancelled: panels.area.close);

    expect(panels.area.close(), isTrue);
    expect(panels.asked, ['question', 'sheet']);
    expect(panels.cover, PageCover.none);
  });
}

void _coverTests() {
  test('the page is covered until the last panel leaves, blurred while one of '
      'them asks for it', () {
    final panels = _Panels();
    expect(panels.cover, PageCover.none);

    final menu = panels.open('item menu', blursPage: false);
    expect(panels.cover, PageCover.sharp);

    final dialog = panels.open('dialog');
    expect(panels.cover, PageCover.blurred);

    final upperMenu = panels.open('upper menu', blursPage: false);
    expect(panels.cover, PageCover.blurred);

    dialog.leave();
    dialog.leave();
    expect(panels.cover, PageCover.sharp);

    menu.leave();
    expect(panels.cover, PageCover.sharp);

    upperMenu.leave();
    expect(panels.cover, PageCover.none);
  });

  test('the mini player is covered while one of the panels lies over it', () {
    final panels = _Panels();
    final heard = <bool>[];
    final isCovered = panels.area.isPlayerCovered;
    isCovered.addListener(() => heard.add(isCovered.value));
    expect(isCovered.value, isFalse);

    final sheet = panels.open('sheet');
    expect(isCovered.value, isFalse);

    final menu = panels.open('item menu', coversPlayer: true);
    final dialog = panels.open('dialog');
    expect(isCovered.value, isTrue);

    menu.leave();
    expect(isCovered.value, isFalse);
    dialog.leave();
    sheet.leave();
    expect(heard, [true, false]);
  });

  test('over many steps the area knows which panels are open', () {
    final random = Random(11);
    final panels = _Panels();
    final open = <({String name, bool blurs, OpenPanel panel})>[];

    for (var step = 0; step < 300; step++) {
      switch (random.nextInt(6)) {
        case 0 || 1 || 2:
          final name = 'panel $step';
          final blurs = random.nextInt(3) == 0;
          if (random.nextInt(4) == 0) panels.sending.add(name);
          final panel = panels.open(name, blursPage: blurs);
          open.add((name: name, blurs: blurs, panel: panel));
        case 3 || 4 when open.isNotEmpty:
          open.removeAt(random.nextInt(open.length)).panel.leave();
        case 5:
          panels.asked.clear();
          final answer = panels.area.close();
          expect(panels.asked, [for (final it in open.reversed) it.name]);
          open.removeWhere((it) => !panels.sending.contains(it.name));
          expect(answer, open.isEmpty, reason: 'the answer in step $step');
      }

      final expected = switch (open) {
        [] => PageCover.none,
        _ when open.any((it) => it.blurs) => PageCover.blurred,
        _ => PageCover.sharp,
      };
      expect(panels.cover, expected, reason: 'after step $step');
    }
  });
}

/// A page that notes the area it finds each time it builds.
class _AreaReader {
  final found = <PanelArea>[];

  late final page = Builder(
    builder: (context) {
      found.add(PageFrameScope.panelAreaOf(context));
      return const SizedBox();
    },
  );
}

void _scopeTests() {
  testWidgets('a page finds the area of the nearest frame that has one, and '
      'then the one that takes its place', (tester) async {
    final reader = _AreaReader();
    Future<void> pump(PanelArea area) => tester.pumpWidget(
      PageFrameScope(
        panelArea: area,
        child: PageFrameScope(toTopCount: 1, child: reader.page),
      ),
    );
    final first = PanelArea();
    final second = PanelArea();

    await pump(first);
    await pump(second);

    expect(reader.found, [first, second]);
  });

  testWidgets('without a frame both heights are 0 and a panel comes and goes', (
    tester,
  ) async {
    final alone = _AreaReader();
    final inScope = _AreaReader();
    await tester.pumpWidget(alone.page);
    await tester.pumpWidget(PageFrameScope(child: inScope.page));

    for (final reader in [alone, inScope]) {
      final area = reader.found.single;
      expect(area.clearHeights.value, (bar: 0.0, tabs: 0.0));

      final panel = area.enter(
        blursPage: true,
        coversPlayer: false,
        cancel: () => true,
        remove: () {},
      );
      panel.leave();
      expect(area.close(), isTrue);
    }
  });
}
