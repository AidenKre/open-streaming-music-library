import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/common/sync_line.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import '../design/page_stage.dart';
import '../design/print_piece.dart';
import 'page_state_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _fillTests();
  _readyTests();
  _tryAgainTests();
}

/// One of each status that is not ready, with all it can have.
const _others = <LoadStatus>[
  LoadingStatus(),
  LoadingStatus(done: 1204, total: 48213),
  EmptyStatus(actions: [.uploadFiles]),
  EmptyStatus(message: 'No singles'),
  ErrorStatus(
    message: "Couldn't reach the server",
    reason: 'It did not respond (timeout after 30 s).',
    canRetry: true,
    actions: [.playOffline],
  ),
];

const _rowsThatLoad = LoadingLook(
  shape: .rows,
  sentence: 'Covers and titles appear as they arrive.',
);

void _fillTests() {
  for (final size in [compactWindow, wideWindow]) {
    testWidgets('every status leaves the header where it is and fills the rest '
        'of the window, without the rows of the page, at ${size.width}', (
      tester,
    ) async {
      final built = <int>[];
      final slivers = [pageRows(3, onBuild: built.add)];
      final stage = PageStateStage(tester, size: size);
      await stage.show(const ReadyStatus(), slivers: slivers);
      final header = targetOf(tester, headerPart);
      final top = stage.body.top;
      expect(tester.getTopLeft(rowAt(0)), Offset(0, top));
      expect(stage.body.height, 3 * rowHeight);

      built.clear();
      for (final status in _others) {
        await stage.show(status, loading: _rowsThatLoad, slivers: slivers);

        final reason = '${status.runtimeType}';
        expect(targetOf(tester, headerPart), header, reason: reason);
        final body = stage.body;
        expect(body.top, top, reason: reason);
        expect(body.height, closeTo(size.height - top, 0.1), reason: reason);
        expect(stage.position.maxScrollExtent, closeTo(0, 0.1));
        expect(tester.takeException(), isNull, reason: reason);
      }
      expect(built, isEmpty);

      await stage.show(const ReadyStatus(), slivers: slivers);
      expect(built.toSet(), {0, 1, 2});
    });
  }

  for (final size in [compactWindow, wideWindow]) {
    testWidgets('no status scrolls in a window whose padding takes room above '
        'the header and below the page, at ${size.width}', (tester) async {
      const bottom = 34.0;
      final stage = PageStateStage(tester, size: size);
      tester.view.padding = const FakeViewPadding(top: 47, bottom: bottom);
      for (final status in _others) {
        await stage.show(status, loading: _rowsThatLoad);

        final reason = '${status.runtimeType}';
        expect(targetOf(tester, headerPart).top, greaterThanOrEqualTo(47));
        expect(stage.position.maxScrollExtent, closeTo(0, 0.1), reason: reason);
        final (:top, :height) = stage.body;
        expect(
          height,
          closeTo(size.height - top - bottom, 0.1),
          reason: reason,
        );
      }
    });
  }

  testWidgets('in a window that is too low, with large text, the page scrolls '
      'to the last button and the last words', (tester) async {
    setTextScale(tester, 1.3);
    final stage = PageStateStage(tester, size: const Size(390, 260));
    for (final (status, last) in const <(LoadStatus, String)>[
      (EmptyStatus(actions: [.uploadFiles, .retrySync]), 'Retry sync'),
      (
        ErrorStatus(
          message: "Couldn't reach the server",
          canRetry: true,
          actions: [.playOffline],
        ),
        'Play offline',
      ),
    ]) {
      await stage.show(status);
      expect(stage.position.maxScrollExtent, greaterThan(50), reason: last);

      stage.reports.clear();
      await pressButton(tester, last);
      expect(stage.reports, hasLength(1), reason: last);
      expect(tester.takeException(), isNull);
    }

    await stage.show(const LoadingStatus(), loading: _rowsThatLoad);
    stage.position.jumpTo(stage.position.maxScrollExtent);
    await tester.pump();
    final words = linesOf(tester, pageFinder).last;
    expect(words.text, endsWith('arrive.'));
    expect(words.rect.bottom, inInclusiveRange(100, 260));
    expect(tester.takeException(), isNull);
  });
}

/// A page with [count] rows below [line], whose syncs end with [refreshed].
/// [onSync] is told the button that asked for each.
PageSpec _readyPage(
  int count, {
  required SyncLine line,
  required Future<void> refreshed,
  ValueChanged<int>? onBuild,
  ValueChanged<String>? onSync,
}) => PageSpec(
  title: const PageTitle('Library'),
  refresh: RefreshButton(
    onRefresh: () async {
      onSync?.call('Refresh');
      await refreshed;
    },
  ),
  body: [
    PageState(
      status: const ReadyStatus(),
      onAction: (_) {},
      onTryAgain: () {},
      slivers: [
        SliverToBoxAdapter(
          child: SyncLineView(
            line: line,
            onTryAgain: () async {
              onSync?.call('Try again');
              await refreshed;
            },
            onOpenSettings: () {},
          ),
        ),
        pageRows(count, onBuild: onBuild),
      ],
    ),
  ],
);

void _tryAgainTests() {
  testWidgets('Try again after a failed sync takes no second press until the '
      'sync is over, and neither does Refresh', (tester) async {
    final gate = Completer<void>();
    final asked = <String>[];
    await PageStage(tester).show(
      _readyPage(
        3,
        line: const SyncFailedLine(),
        refreshed: gate.future,
        onSync: asked.add,
      ),
    );
    Future<void> pressBoth() async {
      await pressButton(tester, 'Try again');
      await tester.tap(find.byType(RefreshButton));
      await tester.pump();
    }

    await pressBoth();
    await pressBoth();
    expect(asked, ['Try again']);

    gate.complete();
    await tester.pumpAndSettle();
    await pressBoth();
    expect(asked, ['Try again', 'Try again', 'Refresh']);
  });
}

void _readyTests() {
  for (final count in [3, 300]) {
    testWidgets('a ready page shows its $count rows, built as they are needed, '
        'while its refresh runs and after it has failed', (tester) async {
      final stage = PageStage(tester);
      final refresh = Completer<void>();
      final built = <int>{};
      Future<void> show(SyncLine line) => stage.show(
        _readyPage(
          count,
          line: line,
          refreshed: refresh.future,
          onBuild: built.add,
        ),
      );

      await show(const NoSyncLine());
      final rowsTop = stage.firstRowSeen;
      expect(rowsTop.row, 0);
      expect(built.length, lessThanOrEqualTo(60));

      await tester.tap(find.byType(RefreshButton));
      await show(const SyncingLine());
      final whileRunning = stage.firstRowSeen;
      expect(whileRunning.row, 0);
      expect(whileRunning.top, rowsTop.top);

      refresh.complete();
      await show(const SyncFailedLine());
      await tester.pumpAndSettle();
      expect(stage.firstRowSeen.row, 0);
      expect(stage.firstRowSeen.top, greaterThan(rowsTop.top));

      await stage.scrollTo(stage.position.maxScrollExtent);
      expect(tester.getRect(rowAt(count - 1)).bottom, lessThan(844.1));
      final offset = stage.offset;
      await show(const NoSyncLine());
      await tester.pumpAndSettle();
      expect(rowAt(count - 1), findsOneWidget);
      expect(stage.offset, lessThanOrEqualTo(offset));
    });
  }

  testWidgets('the first row keeps its place while a sync runs, whatever the '
      'last one said, and a failed sync is told once it has ended', (
    tester,
  ) async {
    final stage = PageStage(tester);
    // Each says something else about the end before it.
    const ends = [
      NoSyncLine(),
      SyncFailedLine(),
      SyncRefusedLine('Ask the owner.'),
      SyncRefusedLine('The folder of the library cannot be read.'),
      NoSyncLine(),
    ];
    for (final end in ends) {
      Future<({int row, double top, bool isTold})> rowsWith(
        SyncLine line,
      ) async {
        await stage.show(
          _readyPage(300, line: line, refreshed: Future.value()),
        );
        final (:row, :top) = stage.firstRowSeen;
        final message = end.message;
        final isTold =
            message != null && find.text(message).evaluate().isNotEmpty;
        return (row: row, top: top, isTold: isTold);
      }

      final before = await rowsWith(end);
      expect((before.row, before.isTold), (0, end.isFailure));
      expect(await rowsWith(const SyncingLine()), before);
      expect(find.text(SyncingLine.sentence), findsNothing);
      expect(await rowsWith(end), before);
    }
  });

  testWidgets('a page that scrolled keeps its place when its refresh starts '
      'and fails', (tester) async {
    final stage = PageStage(tester);
    Future<void> show(SyncLine line) =>
        stage.show(_readyPage(300, line: line, refreshed: Future.value()));
    await show(const NoSyncLine());
    await stage.scrollTo(4000);

    for (final line in const [SyncingLine(), SyncFailedLine()]) {
      await show(line);
      expect(stage.offset, 4000);
      expect(stage.firstRowSeen.row, inInclusiveRange(70, 80));
    }
  });
}
