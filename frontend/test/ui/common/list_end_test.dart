import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/page_spec.dart';

import '../../helpers/app_fonts.dart';
import '../design/page_stage.dart';
import 'page_state_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _listEndTests();
}

const _message = "Couldn't load more tracks.";

/// Shows three rows with a [ListEnd] after them, and returns the room that
/// takes. A press on 'Try again' goes to [reports].
Future<double> _show(
  WidgetTester tester,
  PageStage stage,
  LoadStatus status, {
  List<String>? reports,
}) async {
  await stage.show(
    PageSpec(
      body: [
        pageRows(3),
        ListEnd(status: status, onTryAgain: () => reports!.add(tryAgain)),
      ],
    ),
  );
  expect(tester.takeException(), isNull);
  expect(tester.getRect(rowAt(2)).bottom, 3 * rowHeight);
  // Without any height it counts as offstage.
  return tester
      .renderObject<RenderSliver>(find.byType(ListEnd, skipOffstage: false))
      .geometry!
      .scrollExtent;
}

void _listEndTests() {
  testWidgets('the end of a list that loads more says so after the rows, '
      'in muted words, without a number and without a button', (tester) async {
    final room = await _show(
      tester,
      PageStage(tester),
      const LoadingStatus(done: 50, total: 300),
    );

    expect(room, greaterThan(18));
    expect(lineOnPage(tester, 'Loading more…').top, greaterThan(150));
    await expectStatusLook(tester, 'Loading more…', hasFailed: false);
    expect(linesOnPage(tester).join(), isNot(contains(RegExp('[0-9]'))));
    expect(buttonsFinder, findsNothing);
  });

  testWidgets("the end of a list that failed says why, with 'Try again' only "
      'where that can help, and reports each press on it once', (tester) async {
    final stage = PageStage(tester);
    final reports = <String>[];
    for (final canRetry in [true, false]) {
      final status = ErrorStatus(
        message: _message,
        canRetry: canRetry,
        actions: const [.playOffline],
      );
      await _show(tester, stage, status, reports: reports);

      expect(lineOnPage(tester, _message).top, greaterThan(150));
      await expectStatusLook(tester, _message, hasFailed: true);
      expect(buttonLabels(tester), [if (canRetry) 'Try again']);
    }
    expect(reports, isEmpty);

    const status = ErrorStatus(message: _message, canRetry: true);
    await _show(tester, stage, status, reports: reports);
    await pressButton(tester, 'Try again');
    expect(reports, [tryAgain]);
    await pressButton(tester, 'Try again');
    expect(reports, [tryAgain, tryAgain]);
  });

  testWidgets('the end of a list with nothing more to load takes no room', (
    tester,
  ) async {
    final stage = PageStage(tester);
    for (final status in const <LoadStatus>[
      ReadyStatus(),
      EmptyStatus(message: 'No singles', actions: [.uploadFiles]),
    ]) {
      expect(
        await _show(tester, stage, status),
        0,
        reason: '${status.runtimeType}',
      );
      expect(linesOnPage(tester), isEmpty, reason: '${status.runtimeType}');
      expect(buttonsFinder, findsNothing, reason: '${status.runtimeType}');
    }
  });
}
