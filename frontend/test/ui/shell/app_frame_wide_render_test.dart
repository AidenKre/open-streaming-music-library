import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/top_bar/top_bar.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/top_bar/fake_top_bar.dart';
import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/sample_bell.dart';
import '../design/buttons.dart' show buttonNamed;
import '../design/print_piece.dart' show linesOf;
import '../design/sample_pictures.dart';
import 'app_frame_samples.dart';
import 'app_frame_wide_samples.dart';

/// What a picture shows of the frame.
class _Scene {
  const _Scene(
    this.state,
    this.tab, {
    this.isQueueOpen = false,
    this.bannerCount = 0,
    this.isOffline = false,
    this.hasSelectBar = false,
    this.isPlaying = true,
    this.hasDialog = false,
    this.themes = const ['dark'],
  });

  final String state;

  /// The tab whose link is marked. Null for the page Settings.
  final ShellTab? tab;

  final bool isQueueOpen;
  final int bannerCount;
  final bool isOffline;
  final bool hasSelectBar;
  final bool isPlaying;
  final bool hasDialog;
  final List<String> themes;

  /// The word of the marked link.
  String get link => _wordOf(tab);
}

String _wordOf(ShellTab? tab) => tab?.label ?? 'Settings';

const _bothThemes = ['dark', 'light'];

const _scenes = [
  _Scene('home', .home, themes: _bothThemes),
  _Scene('library', .library, themes: _bothThemes),
  _Scene('search', .search, themes: _bothThemes),
  _Scene('settings', null, themes: _bothThemes),
  _Scene('home_queue_open', .home, isQueueOpen: true),
  _Scene('library_queue_open', .library, isQueueOpen: true),
  _Scene('search_queue_open', .search, isQueueOpen: true),
  _Scene('settings_queue_open', null, isQueueOpen: true),
  _Scene('one_banner', .home, bannerCount: 1),
  _Scene('banner_queue_open', .home, isQueueOpen: true, bannerCount: 1),
  _Scene('three_banners', .library, bannerCount: 3),
  _Scene('offline', .home, bannerCount: 1, isOffline: true),
  _Scene('page_bar', .library, hasSelectBar: true),
  _Scene('nothing_playing', .library, isPlaying: false),
  _Scene('dialog', .library, hasDialog: true),
];

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  _renderTests();
  _narrowRenderTests();
}

void _renderTests() {
  for (final scene in _scenes) {
    for (final theme in scene.themes) {
      testWidgets('the wide frame with ${scene.state.replaceAll('_', ' ')} has '
          'its links and buttons where the approved page has them, $theme', (
        tester,
      ) async {
        await _drawScene(
          tester,
          scene,
          theme: theme,
          expectInState: () {
            _expectTopBar(tester, scene);
            _expectBottomBar(tester, scene);
            _expectBanners(tester, scene);
          },
        );
      });
    }
  }
}

void _narrowRenderTests() {
  testWidgets('a frame 1000 wide has no docked queue, though it is open, and '
      'all its other parts; with the text at 130% Shuffle library and the '
      'connection are left out whole', (tester) async {
    await _drawScene(
      tester,
      const _Scene('narrow', .library, isQueueOpen: true),
      theme: 'dark',
      width: 1000,
      textScales: [1, 1.3],
      expectInState: () {
        expect(find.byType(SampleDockedQueue), findsNothing);
        expect(find.byType(SampleBell).hitTestable(), findsOneWidget);
        expect(buttonNamed('Queue 7').hitTestable(), findsOneWidget);

        final isTextUnscaled = tester.platformDispatcher.textScaleFactor == 1;
        final shuffle = find.byType(ShuffleLibraryButton);
        final connection = find.text('219 tracks');
        for (final extra in [shuffle, connection]) {
          expect(
            extra.hitTestable(),
            isTextUnscaled ? findsOneWidget : findsNothing,
          );
        }
        if (isTextUnscaled) {
          expect(tester.getRect(connection).right, closeTo(960, 1));
        }
      },
    );
  });
}

Future<void> _drawScene(
  WidgetTester tester,
  _Scene scene, {
  required String theme,
  double width = 1280,
  List<double> textScales = const [1],
  required VoidCallback expectInState,
}) async {
  final cover = sampleCover();
  await captureRenders(
    tester,
    page: 'app_frame_wide',
    state: '${scene.state}_$theme',
    widths: [width],
    height: 800,
    textScales: textScales,
    builder: (_) => ProviderScope(
      overrides: topBarFakes(
        topBarSamples[scene.isOffline ? 'offline' : 'online']!,
      ),
      child: osmlApp(osmlThemes[theme]!, _SceneFrame(scene, cover)),
    ),
    beforeCapture: (tester) async {
      await tester.pumpAndSettle();
      _goTo(tester, scene.tab);
      await tester.pumpAndSettle();
      if (scene.hasDialog) {
        tester.state<SampleDialogState>(find.byType(SampleDialog)).open();
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      expectInState();
    },
  );
}

/// Opens [tab], or the page Settings for null.
void _goTo(WidgetTester tester, ShellTab? tab) {
  final navigation = ProviderScope.containerOf(
    tester.element(find.byType(AppFrame)),
  ).read(navigationCommandsProvider);
  switch (tab) {
    case null:
      navigation.open(const OpenSettings());
    case final tab:
      navigation.selectTab(tab);
  }
}

/// The frame of a [scene], with the sample parts in its places.
class _SceneFrame extends ConsumerWidget {
  const _SceneFrame(this.scene, this.cover);

  final _Scene scene;
  final ui.Image cover;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tab = ref.watch(navigationProvider.select((now) => now.tab));
    return SampleDialog(
      place: const RelativeRect.fromLTRB(420, 200, 418, 216),
      frameOf: (page) => AppFrame(
        tab: tab,
        onSelectTab: (_) {},
        queueCount: scene.isPlaying ? 7 : 0,
        markLettering: 'aiden music',
        markLabel: 'Aiden Music',
        bell: const SizedBox(width: 84, child: SampleBell(count: 3)),
        shuffleButton: const ShuffleLibraryButton(),
        connection: const ConnectionText(),
        banners: sampleBanners(scene.bannerCount),
        miniPlayer: (_, _) => const SizedBox(),
        playerControls: (_, _) => scene.isPlaying
            ? SamplePlayerControls(cover: cover)
            : const SampleIdleControls(),
        onOpenPlayer: () {},
        onPressNowPlaying: scene.isPlaying ? () {} : null,
        onPressQueue: () {},
        isQueueOpen: scene.isQueueOpen,
        dockedQueue: const SampleDockedQueue(),
        onAskForQueue: () {},
        onQueuePlaceChanged: (_) {},
        onBottomHeightChanged: (_) {},
        child: page,
      ),
      page: SampleWidePage(
        title: scene.link.toUpperCase(),
        cover: cover,
        selectBar: scene.hasSelectBar
            ? sampleSelectBar(secondLine: 'Albums  ·  32 tracks')
            : null,
      ),
    );
  }
}

/// How far a part may be from its approved place.
const _tolerance = 1.5;

/// Where the approved pages have the words of the links; null is Settings.
const _links = {
  ShellTab.home: Rect.fromLTWH(176, 21, 38, 19),
  ShellTab.library: Rect.fromLTWH(248, 21, 66.5, 19),
  ShellTab.search: Rect.fromLTWH(348.5, 21, 57, 19),
  null: Rect.fromLTWH(439.5, 21, 76, 19),
};

void _expectTopBar(WidgetTester tester, _Scene scene) {
  final lines = linesOf(tester, find.byType(AppFrame));
  for (final MapEntry(key: tab, value: approved) in _links.entries) {
    final link = _wordOf(tab);
    final word = lines.singleWhere((line) => line.text == link).rect;
    // The marked one is turned a little with its slab.
    final within = tab == scene.tab ? 2.5 : _tolerance;
    expect(word, rectMoreOrLessEquals(approved, epsilon: within), reason: link);
  }

  final slab = find.ancestor(
    of: find.text(scene.link),
    matching: find.byType(Slab),
  );
  final marked = _links[scene.tab]!;
  expect(tester.getSize(slab).width, closeTo(marked.width + 18, 1));
  expect(tester.getSize(slab).height, closeTo(27, 1));
  expect(tester.getCenter(slab).dx, closeTo(marked.center.dx, 1));
  expect(tester.getCenter(slab).dy, closeTo(32.5, 1));

  final mark = tester.getRect(find.byType(AppMark));
  expect(mark.left, closeTo(40, 1));
  expect(mark.center.dy, closeTo(31, 3));

  final (bell, shuffle) = scene.isOffline
      ? (
          const Rect.fromLTWH(813.6, 8, 84, 44),
          const Rect.fromLTWH(909.6, 8, 233.4, 44),
        )
      : (
          const Rect.fromLTWH(752.8, 8, 84, 44),
          const Rect.fromLTWH(848.8, 8, 201.2, 44),
        );
  final shuffleButton = tester.getRect(find.byType(ShuffleLibraryButton));
  expect(
    shuffleButton,
    rectMoreOrLessEquals(shuffle, epsilon: 4),
    reason: 'Shuffle library',
  );
  final bellButton = tester.getRect(find.byType(SampleBell));
  expect(
    bellButton,
    rectMoreOrLessEquals(bell, epsilon: 4),
    reason: 'the bell',
  );
  expect(shuffleButton.left - bellButton.right, closeTo(12, 1));
  final connection = tester.getRect(find.byType(ConnectionText));
  expect(connection.right, closeTo(1240, 1));

  final page = tester.getRect(find.byType(SampleWidePage));
  expect(page.top, closeTo(64, 2));
  expect(page.width, scene.isQueueOpen ? 866 : 1280);
}

void _expectBottomBar(WidgetTester tester, _Scene scene) {
  if (scene.hasSelectBar) {
    expect(
      tester.getRect(find.byType(SelectBar)),
      rectMoreOrLessEquals(
        const Rect.fromLTRB(0, 726, 1280, 800),
        epsilon: _tolerance,
      ),
      reason: 'the bar of the page',
    );
    return;
  }

  final queue = buttonNamed(scene.isPlaying ? 'Queue 7' : 'Queue');
  expect(
    tester.getRect(queue),
    rectMoreOrLessEquals(
      const Rect.fromLTWH(1090, 747, 126, 44),
      epsilon: _tolerance,
    ),
    reason: 'Queue',
  );
  expect(tester.widget<Button>(queue).kind, switch (scene) {
    _Scene(isPlaying: false) => ButtonKind.quiet,
    _Scene(isQueueOpen: true) => ButtonKind.primary,
    _ => ButtonKind.outlined,
  });
  if (scene.isPlaying) {
    expect(
      tester.getRect(buttonNamed('Now playing')),
      rectMoreOrLessEquals(
        const Rect.fromLTWH(912, 747, 164, 44),
        epsilon: _tolerance,
      ),
      reason: 'Now playing',
    );
    expect(
      tester.getRect(find.byType(SamplePlayerControls)),
      rectMoreOrLessEquals(
        const Rect.fromLTRB(40, 738, 898, 800),
        epsilon: _tolerance,
      ),
      reason: 'the controls',
    );
  }
  if (scene.hasDialog) {
    final dimmed = find.byKey(const ValueKey('dimmed'));
    expect(tester.getRect(dimmed).bottom, 738);
  }
}

void _expectBanners(WidgetTester tester, _Scene scene) {
  final banners = find.byType(SampleBanner);
  expect(banners, findsNWidgets(scene.bannerCount));
  if (scene.bannerCount == 0) return;
  final (left, right) = scene.isQueueOpen ? (556.0, 840.0) : (880.0, 1216.0);
  expect(tester.getRect(banners.last).left, left);
  expect(tester.getRect(banners.last).right, right);
  expect(tester.getRect(banners.last).bottom, 738);
}
