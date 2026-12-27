import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_spec.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/page_samples.dart';
import '../design/page_stage.dart';
import '../design/print_piece.dart';
import '../design/sample_pictures.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

const _loading = LoadingStatus(done: 1204, total: 48213);

void _renderTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets(
      'a page with a kept offset shows its header while it loads, and '
      'its rows at that offset once they are there, $theme',
      (tester) async {
        for (final window in [compactWindow, wideWindow]) {
          await _draw(tester, theme, window, isLoaded: false);
          await _draw(tester, theme, window, isLoaded: true);
        }
      },
    );
  }
}

/// Draws the page while it loads, or in the first frame after that.
Future<void> _draw(
  WidgetTester tester,
  String theme,
  Size window, {
  required bool isLoaded,
}) async {
  final cover = sampleCover();
  final albums = SamplePages(cover, isWide: window == wideWindow).library();
  PageSpec spec(LoadStatus status) => PageSpec(
    title: const PageTitle('Library'),
    awaitsList: status is! ReadyStatus,
    body: [
      PageState(
        status: status,
        loading: const LoadingLook(
          label: 'Loading your library…',
          shape: .covers,
        ),
        onAction: (_) {},
        onTryAgain: () {},
        slivers: albums.body,
      ),
    ],
  );
  final shown = ValueNotifier(spec(_loading));
  addTearDown(shown.dispose);

  await captureRenders(
    tester,
    page: 'kept_place',
    state: '${isLoaded ? 'landed' : 'loading'}_$theme',
    widths: [window.width],
    height: window.height,
    builder: (_) => osmlApp(
      osmlThemes[theme]!,
      PageFrameScope(
        startOffset: 700,
        child: ValueListenableBuilder(
          valueListenable: shown,
          builder: (_, spec, _) => SampleApp(spec: spec, cover: cover),
        ),
      ),
    ),
    beforeCapture: (tester) async {
      await tester.pump();
      if (isLoaded) {
        shown.value = spec(const ReadyStatus());
        await tester.pump();
      }
      expect(tester.takeException(), isNull);
      final words = [
        for (final line in linesOf(tester, find.byType(SampleApp))) line.text,
      ];
      expect(words.contains('LIBRARY'), !isLoaded);
      expect(words.contains('Loading your library…'), !isLoaded);
    },
  );
}
