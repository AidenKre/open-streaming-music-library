import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/slab.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/render_capture.dart';
import '../../../helpers/test_offline.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/common/approved_job_rows.dart';
import '../../../ui/common/cover_stage.dart'
    show CoverScope, approvedCovers, untilEveryPicture;
import '../../../ui/design/approved_page_places.dart';
import '../../../ui/shell/sample_frame.dart';
import '../../player/view/player_stage.dart' show playerOverrides, playerWith;
import '../../top_bar/fake_top_bar.dart';
import 'downloads_page_stage.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages.
void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _listTests();
  _failedTests();
  _emptyAndOfflineTests();
}

/// Draws the page in [state] at both sizes of the approved pages, as
/// `downloads_<name>_<width>w_1x.png`, and has [expectDrawn] look at each.
Future<void> _draw(
  WidgetTester tester,
  DownloadsState state, {
  required String name,
  required void Function(Size window) expectDrawn,
}) async {
  final covers = await approvedCovers(tester, {0, 1, 4});
  for (final window in [compactWindow, wideWindow]) {
    await captureRenders(
      tester,
      page: 'downloads',
      state: name,
      widths: [window.width],
      height: window.height,
      builder: (_) => ProviderScope(
        overrides: [
          ...downloadsFakes(state),
          ...playerOverrides(
            playerWith(coverArtId: 0, shuffleOn: true, repeatMode: .all),
          ),
          ...topBarFakes(
            topBarSamples[state.isOffline ? 'offline' : 'online']!,
          ),
        ],
        child: CoverScope(
          covers: covers,
          offline: TestOffline(state.isOffline),
          style: .asciiFullColor,
          child: osmlApp(
            .dark,
            const AppFrameWithSamples(child: DownloadsPage()),
          ),
        ),
      ),
      beforeCapture: (tester) async {
        await untilEveryPicture(tester);
        _openFromSettings(tester);
        await tester.pump();

        expect(tester.takeException(), isNull);
        expectDrawn(window);
      },
    );
  }
}

/// Has the navigation say that the page is open above Settings, on the tab that
/// the frame shows. A wide frame marks Settings then. The tabs of a compact one
/// have no unmarked state, so Library stays marked there.
void _openFromSettings(WidgetTester tester) {
  ProviderScope.containerOf(
      tester.element(find.byType(DownloadsPage)),
    ).read(navigationCommandsProvider)
    ..open(const OpenSettings(), tab: .library)
    ..open(const OpenDownloads());
}

/// What the app words another way than the approved pages.
const _reworded = {
  'Could not download this track.': generalSentence,
  'Mira Velde  ·  7.0 MB  ·  192 kbps': 'Mira Velde  ·  7 MB  ·  192 kbps',
};

void _approvedTests() {
  testWidgets('the page stands where the approved pages have it', (
    tester,
  ) async {
    await _draw(
      tester,
      approvedDownloads,
      name: 'ready',
      expectDrawn: (window) {
        final approved = approvedJobs.singleWhere(
          (page) => page.name == 'downloads' && page.screen == window,
        );
        for (final job in approved.jobs) {
          expectTextsAt(tester, {
            for (final MapEntry(key: line, value: at) in job.lines.entries)
              _reworded[line] ?? line: at,
          });
          expectButtonsAt(tester, {
            for (final (:label, isMain: _, :at) in job.buttons) label: at,
          });
        }
        window == compactWindow
            ? _expectCompactHead(tester)
            : _expectWideHead(tester);
      },
    );
  });
}

void _expectCompactHead(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(10, 4, 95.8, 44),
    'Download music': Rect.fromLTWH(14, 136, 362, 44),
    'Clear': Rect.fromLTWH(286, 664, 90, 44),
  });
  expectTextsAt(tester, const {
    '3 active  ·  8 queued  ·  192 kbps': Offset(18, 108),
    'ACTIVE': Offset(16, 190),
    'QUEUED': Offset(16, 464),
    'FINISHED': Offset(16, 674),
  });
}

void _expectWideHead(WidgetTester tester) {
  Finder slabUnder(String link) =>
      find.ancestor(of: find.text(link), matching: find.byType(Slab));
  expect(slabUnder('Settings'), findsOneWidget);
  expect(slabUnder('Library'), findsNothing);
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(40, 72, 103.6, 44),
    'Download music': Rect.fromLTWH(1026, 130, 190, 44),
    'Clear': Rect.fromLTWH(1106, 184, 110, 44),
  });
  expectTextsAt(tester, const {
    'Settings': Offset(439.5, 21),
    '3 active  ·  8 queued  ·  192 kbps': Offset(48, 143),
    'ACTIVE': Offset(50, 190),
    'QUEUED': Offset(50, 478),
    'FINISHED': Offset(692, 190),
  });
}

void _listTests() {
  for (final (name, state, title) in [
    ('active', downloadsState(active: approvedActive), 'Hollow Season'),
    ('queued', downloadsState(queued: approvedQueued), 'Paper Hearts'),
    ('finished', downloadsState(finished: approvedSaved), 'Soft Moon'),
  ]) {
    testWidgets('only the list "$name" begins right under the header', (
      tester,
    ) async {
      await _draw(
        tester,
        state,
        name: name,
        expectDrawn: (window) {
          expect(headingsOn(tester), [name.toUpperCase()]);
          expect(
            tester.getRect(downloadRow(title)).top,
            lessThan(window.height / 3),
          );
        },
      );
    });
  }
}

void _failedTests() {
  for (final (name, message, offersTryAgain) in const [
    ('failed', generalSentence, true),
    ('refused', longSentence, false),
  ]) {
    testWidgets('a download that is $name shows its sentence', (tester) async {
      await _draw(
        tester,
        downloadsState(
          finished: [
            failedRow(message: message, offersTryAgain: offersTryAgain),
            ...approvedSaved.take(2),
          ],
        ),
        name: name,
        expectDrawn: (_) => expect(
          spokenLabels(tester),
          contains('Winter Road, Error, $message'),
        ),
      );
    });
  }
}

void _emptyAndOfflineTests() {
  testWidgets('the page without a download shows its message', (tester) async {
    await _draw(
      tester,
      downloadsState(),
      name: 'empty',
      expectDrawn: (_) =>
          expect(find.text(noDownloadsMessage).hitTestable(), findsOneWidget),
    );
  });

  testWidgets('the offline page shows its sentence', (tester) async {
    await _draw(
      tester,
      offlineDownloads,
      name: 'offline',
      expectDrawn: (_) => expect(
        find.text(downloadsOfflineMessage).hitTestable(),
        findsOneWidget,
      ),
    );
  });
}
