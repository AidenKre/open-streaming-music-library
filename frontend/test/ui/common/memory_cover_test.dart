import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/memory_cover.dart';
import 'package:frontend/ui/common/printed_cover.dart';
import 'package:frontend/ui/design/pasted_print.dart';

import '../../helpers/fake_covers.dart';
import '../../helpers/held_prints.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_offline.dart';
import '../design/approved_cover_pictures.dart';
import '../design/print_stage.dart';
import 'cover_stage.dart' show CoverScope;

void main() {
  _printTests();
  _fallbackTests();
}

Future<Uint8List> _png(WidgetTester tester, int album) async {
  final bytes = await tester.runAsync(() async {
    final image = await approvedCoverPicture(album);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  return bytes!;
}

/// A [MemoryCover] of [bytes] in a box of 150 pixels, held as the review holds
/// it; null [bytes] for none.
Future<void> _show(
  WidgetTester tester,
  Uint8List? bytes, {
  required HeldPrints prints,
  CoverStyle style = .asciiFullColor,
}) => tester.pumpWidget(
  CoverScope(
    covers: FakeCovers(),
    offline: TestOffline(false),
    style: style,
    prints: prints.run,
    child: PrintStage(
      children: [
        Positioned(
          left: 20,
          top: 20,
          width: 150,
          height: 150,
          child: ItemCover(child: MemoryCover(bytes)),
        ),
      ],
    ),
  ),
);

bool _hasPicture(WidgetTester tester) => tester
    .widgetList<RawImage>(find.byType(RawImage))
    .any((shown) => shown.image != null);

Future<void> _untilPrinting(WidgetTester tester, HeldPrints prints) =>
    runAsyncUntil(
      tester,
      () => prints.jobs.isNotEmpty,
      reason: 'the print to begin',
    );

void _printTests() {
  testWidgets('the placeholder stands until the one print is there, and a '
      'cover without bytes takes the print from what holds it', (tester) async {
    final bytes = await _png(tester, 7);
    final prints = HeldPrints();
    await _show(tester, bytes, prints: prints);
    expect(find.byType(CoverPlaceholder), findsOneWidget);
    await _untilPrinting(tester, prints);
    await _show(tester, bytes, prints: prints);
    expect(prints.jobs, hasLength(1));
    expect(prints.jobs.single.size.width, greaterThanOrEqualTo(150));

    prints.finish(const Color(0xff336699));
    await runAsyncUntil(
      tester,
      () => _hasPicture(tester),
      reason: 'the print to be shown',
    );
    await tester.pump();
    expect(find.byType(CoverPlaceholder), findsNothing);
    ValueListenable<ui.Image?> held() =>
        tester.widget<PastedPrint>(find.byType(PastedPrint)).print;
    expect(held(), isA<ShownPrint>());
    expect(held().value, isNotNull);

    await _show(tester, await _png(tester, 3), prints: prints);
    expect(find.byType(CoverPlaceholder), findsOneWidget);
    await runAsyncUntil(
      tester,
      () => prints.jobs.length == 2,
      reason: 'the print of the other picture to begin',
    );
    prints.finish(const Color(0xff996633));
    await runAsyncUntil(
      tester,
      () => _hasPicture(tester),
      reason: 'the other print to be shown',
    );

    await _show(tester, null, prints: prints);
    expect(find.byType(CoverPlaceholder), findsOneWidget);
    expect(held().value, isNull);
  });

  testWidgets('a cover that is taken away while its print runs leaves no '
      'error', (tester) async {
    final bytes = await _png(tester, 3);
    final prints = HeldPrints();
    await _show(tester, bytes, prints: prints);
    await _untilPrinting(tester, prints);
    await tester.pumpWidget(const SizedBox());
    prints.finish(const Color(0xff336699));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}

void _fallbackTests() {
  testWidgets('a plain cover is drawn without a print, and what is no picture '
      'shows the placeholder', (tester) async {
    final bytes = await _png(tester, 5);
    final prints = HeldPrints();
    await _show(tester, bytes, prints: prints, style: .plain);
    await runAsyncUntil(
      tester,
      () => _hasPicture(tester),
      reason: 'the picture to be shown',
    );
    expect(prints.jobs, isEmpty);

    await _show(
      tester,
      Uint8List.fromList([1, 2, 3]),
      prints: prints,
      style: .plain,
    );
    await runAsyncUntil(
      tester,
      () => find.byType(CoverPlaceholder).evaluate().isNotEmpty,
      reason: 'the placeholder to stand in',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a print that fails shows the plain picture', (tester) async {
    final bytes = await _png(tester, 9);
    final prints = HeldPrints();
    await _show(tester, bytes, prints: prints);
    await _untilPrinting(tester, prints);
    prints.fail();
    await runAsyncUntil(
      tester,
      () => _hasPicture(tester),
      reason: 'the plain picture to be shown',
    );
    expect(find.byType(CoverPlaceholder), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
