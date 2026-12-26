// Printed covers on a page that is still there but not in sight: which print
// comes first.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/cover_printer.dart';
import 'package:frontend/ui/common/memory_cover.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/run_async_until.dart';
import 'cover_stage.dart';

/// Notes which covers have asked for a print.
class _NotingPrinter extends CoverPrinter {
  _NotingPrinter(super.run);

  final asked = <int>[];

  @override
  Future<ui.Image?> print(
    ImageProvider cover, {
    required CoverDrawing drawing,
    required PicturePixels picture,
    required CoverPrintSize size,
    required int seed,
  }) {
    asked.add(seed);
    return super.print(
      cover,
      drawing: drawing,
      picture: picture,
      size: size,
      seed: seed,
    );
  }

  Future<void> untilAsked(WidgetTester tester, int count) => runAsyncUntil(
    tester,
    () => asked.length == count,
    reason: '$count covers to ask for a print',
  );
}

Widget _covers(List<int> ids) => Row(
  textDirection: TextDirection.ltr,
  children: [
    for (final id in ids) SizedBox.square(dimension: 60, child: Cover(id)),
  ],
);

/// A page of the covers 1 to 3, and [open], which puts one with cover 4 in its
/// place while it stays there.
typedef _Pages = ({Widget pages, void Function() open});

_Pages _underAnOpenedPage() {
  final navigator = GlobalKey<NavigatorState>();
  Route<void> page(List<int> ids) => PageRouteBuilder(
    transitionDuration: Duration.zero,
    pageBuilder: (_, _, _) => _covers(ids),
  );
  return (
    pages: Navigator(
      key: navigator,
      onGenerateRoute: (_) => page(const [1, 2, 3]),
    ),
    open: () => unawaited(navigator.currentState!.push(page(const [4]))),
  );
}

_Pages _onAHiddenTab() {
  final tab = ValueNotifier(0);
  addTearDown(tab.dispose);
  return (
    pages: ValueListenableBuilder(
      valueListenable: tab,
      builder: (_, selected, _) => Column(
        children: [
          Visibility(
            visible: selected == 0,
            maintainState: true,
            child: _covers(const [1, 2, 3]),
          ),
          if (selected == 1) _covers(const [4]),
        ],
      ),
    ),
    open: () => tab.value = 1,
  );
}

void main() {
  setUpAll(loadAppFonts);

  _orderTests();
  _hiddenFromTheStartTests();
}

void _orderTests() {
  for (final (where, build) in [
    ('under an opened page', _underAnOpenedPage),
    ('on a hidden tab', _onAHiddenTab),
  ]) {
    testWidgets('covers $where are printed after the one in sight, in their '
        'own order', (tester) async {
      final picture = stripes();
      final stage = CoverStage(
        tester,
        style: .asciiFullColor,
        ready: {for (var id = 1; id <= 4; id++) id: picture},
      );
      final printer = _NotingPrinter(stage.prints.run);
      addTearDown(printer.dispose);
      final (:pages, :open) = build();
      await stage.show([
        ProviderScope(
          overrides: [coverPrinterProvider.overrideWithValue(printer)],
          child: pages,
        ),
      ], size: 400);
      await printer.untilAsked(tester, 3);
      await stage.untilPrinting(1);

      open();
      await printer.untilAsked(tester, 4);
      for (var print = 2; print <= 4; print++) {
        stage.prints.finish(const Color(0xFF00FF00));
        await stage.untilPrinting(print);
      }

      final [first, second, third, last] = printer.asked;
      expect(last, 4);
      expect(stage.prints.seeds, [first, 4, second, third]);
      stage.prints.finish(const Color(0xFF00FF00));
      await stage.untilLook(coverOf(4), .picture);
    });
  }
}

void _hiddenFromTheStartTests() {
  for (final (name, staysInSight) in [
    ('in sight is printed before the others', true),
    ('that has gone out of sight is printed in its turn', false),
  ]) {
    testWidgets('the picture inside a file $name', (tester) async {
      final picture = stripes();
      final file = await tester.runAsync(() async {
        final data = await picture.toByteData(format: ui.ImageByteFormat.png);
        return data!.buffer.asUint8List();
      });
      final stage = CoverStage(
        tester,
        style: .asciiFullColor,
        ready: {1: picture, 2: picture},
      );
      final printer = _NotingPrinter(stage.prints.run);
      addTearDown(printer.dispose);
      Future<void> show({bool? isFileInSight}) => stage.show([
        ProviderScope(
          overrides: [coverPrinterProvider.overrideWithValue(printer)],
          child: Column(
            children: [
              TickerMode(enabled: false, child: _covers(const [1, 2])),
              if (isFileInSight != null)
                TickerMode(
                  enabled: isFileInSight,
                  child: SizedBox.square(
                    dimension: 60,
                    child: MemoryCover(file),
                  ),
                ),
            ],
          ),
        ),
      ], size: 400);
      await show();
      await printer.untilAsked(tester, 2);
      await stage.untilPrinting(1);
      await show(isFileInSight: true);
      await printer.untilAsked(tester, 3);
      await show(isFileInSight: staysInSight);
      for (var print = 2; print <= 3; print++) {
        stage.prints.finish(const Color(0xFF00FF00));
        await stage.untilPrinting(print);
      }

      final [first, second, ofFile] = printer.asked;
      expect(
        stage.prints.seeds,
        staysInSight ? [first, ofFile, second] : [first, second, ofFile],
      );
      stage.prints.finish(const Color(0xFF00FF00));
      await tester.pump();
    });
  }

  testWidgets('covers that were never in sight are printed after the one that '
      'is', (tester) async {
    final picture = stripes();
    final stage = CoverStage(
      tester,
      style: .asciiFullColor,
      ready: {for (var id = 1; id <= 4; id++) id: picture},
    );
    final printer = _NotingPrinter(stage.prints.run);
    addTearDown(printer.dispose);
    Future<void> show(List<Widget> covers) => stage.show([
      ProviderScope(
        overrides: [coverPrinterProvider.overrideWithValue(printer)],
        child: Column(children: covers),
      ),
    ], size: 400);
    final hidden = TickerMode(enabled: false, child: _covers(const [1, 2, 3]));
    await show([hidden]);
    await printer.untilAsked(tester, 3);
    await stage.untilPrinting(1);

    await show([
      hidden,
      _covers(const [4]),
    ]);
    await printer.untilAsked(tester, 4);
    stage.prints.finish(const Color(0xFF00FF00));
    await stage.untilPrinting(2);

    expect(stage.prints.seeds, [printer.asked.first, 4]);
    stage.prints.finish(const Color(0xFF00FF00));
    await stage.untilLook(coverOf(4), .picture);
  });
}
