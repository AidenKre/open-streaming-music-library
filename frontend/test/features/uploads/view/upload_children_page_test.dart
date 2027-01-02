import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/page_smoke.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'upload_children_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _rowTests();
  _nextPageTests();
  _returnTests();
  _smokeTests();
}

const _failed = ErrorStatus(
  message: "Couldn't load more files.",
  canRetry: true,
);

void _rowTests() {
  testWidgets('each file has its name, status, detail and, where it is ready, '
      'Review tags, and nothing else', (tester) async {
    final stage = ChildrenStage(
      childrenState(
        countsText: '2 files · 1 needs review · 1 failed',
        files: [
          childEntry('b.flac', offersReview: true),
          childEntry(
            'a.flac',
            state: .failed,
            statusText: 'Failed',
            detailText: 'The server could not read it.',
            needsAttention: true,
          ),
        ],
      ),
    );
    await stage.show(tester);
    expect(find.text('2 files · 1 needs review · 1 failed'), findsOneWidget);
    final rows = tester.widgetList<JobRow>(find.byType(JobRow)).toList();
    expect([for (final row in rows) row.title], ['b.flac', 'a.flac']);
    expect([for (final row in rows) row.cover], [null, null]);
    expect(rows.first.details, ['Ready for review']);
    expect(rows.last.details, ['Failed', 'The server could not read it.']);
    expect(rows.last.status!.name, 'failed');
    expect(find.byType(Button).evaluate().length, 2, reason: 'Back and one');

    await tester.tap(buttonNamed('Review tags'));
    expect(stage.commands.calls, ['review b.flac']);

    await stage.change(
      tester,
      childrenState(
        canUseServer: false,
        offReason: 'Unavailable while offline',
        files: [childEntry('b.flac', offersReview: true)],
      ),
    );
    expect(tester.widget<Button>(buttonNamed('Review tags')).enabled, isFalse);
    expect(find.text('Unavailable while offline'), findsOneWidget);
  });
}

void _nextPageTests() {
  testWidgets('the next page is asked for near the end of the list, and never '
      'after it failed', (tester) async {
    final files = [for (var i = 0; i < 100; i++) childEntry('$i.flac')];
    final stage = ChildrenStage(
      childrenState(files: files, nextPage: const LoadingStatus()),
    );
    await stage.show(tester);
    await tester.pump();
    expect(stage.commands.calls, isEmpty);

    await tester.scrollUntilVisible(find.text('99.flac'), 600);
    await tester.pump();
    expect(stage.commands.calls, contains('load more'));

    stage.commands.calls.clear();
    await stage.change(tester, childrenState(files: files, nextPage: _failed));
    await tester.scrollUntilVisible(
      find.text("Couldn't load more files."),
      200,
    );
    await tester.pump();
    expect(stage.commands.calls, isEmpty);
    await tester.tap(buttonNamed('Try again'));
    expect(stage.commands.calls, ['try again']);
  });

  testWidgets('a next page that failed while the server is away offers '
      'nothing and says why', (tester) async {
    final stage = ChildrenStage(
      childrenState(
        files: [childEntry('a.flac')],
        nextPage: const ErrorStatus(
          message: "Couldn't load more files.",
          reason: 'Unavailable while offline',
          canRetry: false,
        ),
      ),
    );
    await stage.show(tester);
    expect(find.text('Unavailable while offline'), findsOneWidget);
    expect(buttonNamed('Try again'), findsNothing);
  });
}

void _returnTests() {
  testWidgets(
    'the files are read again when what lay over the page is closed',
    (tester) async {
      final stage = ChildrenStage(childrenState(files: [childEntry('a.flac')]));
      await stage.show(tester);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          PageRouteBuilder<void>(pageBuilder: (_, _, _) => const SizedBox()),
        ),
      );
      await tester.pumpAndSettle();
      expect(stage.commands.calls, isEmpty);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(stage.commands.calls, ['shown again']);
    },
  );

  testWidgets('a return from another tab or page is left to the arrival of '
      'the page', (tester) async {
    final isShown = ValueNotifier(true);
    addTearDown(isShown.dispose);
    final stage = ChildrenStage(childrenState(files: [childEntry('a.flac')]));
    await stage.show(
      tester,
      around: (page) => ValueListenableBuilder(
        valueListenable: isShown,
        builder: (_, shown, child) => PageFrameScope(
          isInView: shown,
          child: Visibility(visible: shown, maintainState: true, child: child!),
        ),
        child: page,
      ),
    );
    for (final shown in [false, true]) {
      isShown.value = shown;
      await tester.pumpAndSettle();
    }
    expect(stage.commands.calls, isEmpty);
  });
}

final _states = {
  'loading': childrenState(
    status: const LoadingStatus(),
    archiveName: null,
    offReason: 'Unavailable while offline',
    canUseServer: false,
  ),
  'listed': childrenState(
    countsText: '1 file · 1 needs review',
    files: [childEntry('a.flac', offersReview: true)],
  ),
  'failed': childrenState(
    status: const ErrorStatus(
      message: "Couldn't load the files in this archive.",
      canRetry: true,
    ),
  ),
  'next page failed': childrenState(
    files: [childEntry('a.flac')],
    nextPage: _failed,
  ),
};

void _smokeTests() {
  testWidgets(
    'the page of an archive holds in each state, at every width and size of '
    'text',
    (tester) => smokePage<UploadChildrenState>(
      tester,
      page: const UploadChildrenPage(childrenOpened),
      states: _states,
      statusOf: null,
      overridesFor: (state) => ChildrenStage(state).overrides,
    ),
  );
}
