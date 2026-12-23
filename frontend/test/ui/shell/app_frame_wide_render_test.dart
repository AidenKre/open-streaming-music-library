import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/covered_page_sample.dart' show sampleCover;
import '../design/print_piece.dart' show linesOf;
import 'app_frame_samples.dart';
import 'app_frame_wide_samples.dart';

/// What a picture shows of the frame.
class _Scene {
  const _Scene(
    this.state,
    this.link, {
    this.isQueueOpen = false,
    this.bannerCount = 0,
    this.isOffline = false,
    this.hasSelectBar = false,
    this.isPlaying = true,
    this.hasDialog = false,
    this.themes = const ['dark'],
  });

  final String state;

  /// The link that is marked.
  final String link;

  final bool isQueueOpen;
  final int bannerCount;
  final bool isOffline;
  final bool hasSelectBar;
  final bool isPlaying;
  final bool hasDialog;
  final List<String> themes;
}

const _bothThemes = ['dark', 'light'];

const _scenes = [
  _Scene('home', 'Home', themes: _bothThemes),
  _Scene('library', 'Library', themes: _bothThemes),
  _Scene('search', 'Search', themes: _bothThemes),
  _Scene('settings', 'Settings', themes: _bothThemes),
  _Scene('home_queue_open', 'Home', isQueueOpen: true),
  _Scene('library_queue_open', 'Library', isQueueOpen: true),
  _Scene('search_queue_open', 'Search', isQueueOpen: true),
  _Scene('settings_queue_open', 'Settings', isQueueOpen: true),
  _Scene('one_banner', 'Home', bannerCount: 1),
  _Scene('three_banners', 'Library', bannerCount: 3),
  _Scene('offline', 'Home', bannerCount: 1, isOffline: true),
  _Scene('page_bar', 'Library', hasSelectBar: true),
  _Scene('nothing_playing', 'Library', isPlaying: false),
  _Scene('dialog', 'Library', hasDialog: true),
];

void main() {
  setUpAll(loadAppFonts);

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
          },
        );
      });
    }
  }
}

void _narrowRenderTests() {
  testWidgets('a frame 1000 wide has all its parts at both text sizes and no '
      'docked queue, though it is open', (tester) async {
    await _drawScene(
      tester,
      const _Scene('narrow', 'Library', isQueueOpen: true),
      theme: 'dark',
      width: 1000,
      textScales: [1, 1.3],
      expectInState: () {
        expect(find.byType(SampleDockedQueue), findsNothing);
        expect(find.byType(SampleBell).hitTestable(), findsOneWidget);
        expect(_buttonOf('Queue 7').hitTestable(), findsOneWidget);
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
      child: osmlApp(osmlThemes[theme]!, _SceneFrame(scene, cover)),
    ),
    beforeCapture: (tester) async {
      await tester.pumpAndSettle();
      _goTo(tester, scene.link);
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

/// Brings the navigation to where the [link] is the marked one.
void _goTo(WidgetTester tester, String link) {
  final navigation = ProviderScope.containerOf(
    tester.element(find.byType(AppFrame)),
  ).read(navigationCommandsProvider);
  if (link == 'Settings') {
    navigation.open(const OpenSettings());
  } else {
    navigation.selectTab(
      ShellTab.values.singleWhere((tab) => tab.label == link),
    );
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
        bell: const SizedBox(width: 84, child: SampleBell()),
        shuffleButton: SampleShuffleButton(isOffline: scene.isOffline),
        connection: SampleConnection(isOffline: scene.isOffline),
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
        selectBar: scene.hasSelectBar ? const SampleWideSelectBar() : null,
      ),
    );
  }
}

Finder _buttonOf(String label) =>
    find.byWidgetPredicate((part) => part is Button && part.label == label);

/// Expects [rect] to be as the approved page has it, but for [within] a pixel
/// or two.
void _expectAt(Rect rect, Rect approved, String name, {double within = 1.5}) {
  expect(rect.left, closeTo(approved.left, within), reason: '$name, left');
  expect(rect.top, closeTo(approved.top, within), reason: '$name, top');
  expect(rect.right, closeTo(approved.right, within), reason: '$name, right');
  expect(
    rect.bottom,
    closeTo(approved.bottom, within),
    reason: '$name, bottom',
  );
}

/// Where the approved pages have the words of the links.
const _links = {
  'Home': Rect.fromLTWH(176, 21, 38, 19),
  'Library': Rect.fromLTWH(248, 21, 66.5, 19),
  'Search': Rect.fromLTWH(348.5, 21, 57, 19),
  'Settings': Rect.fromLTWH(439.5, 21, 76, 19),
};

void _expectTopBar(WidgetTester tester, _Scene scene) {
  final lines = linesOf(tester, find.byType(AppFrame));
  for (final MapEntry(key: link, value: approved) in _links.entries) {
    final word = lines.singleWhere((line) => line.text == link).rect;
    // The marked one is turned a little with its slab.
    _expectAt(word, approved, link, within: link == scene.link ? 2.5 : 1.5);
  }

  final slab = find.ancestor(
    of: find.text(scene.link),
    matching: find.byType(Slab),
  );
  final marked = _links[scene.link]!;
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
  final shuffleButton = tester.getRect(find.byType(SampleShuffleButton));
  _expectAt(shuffleButton, shuffle, 'Shuffle library', within: 4);
  final bellButton = tester.getRect(find.byType(SampleBell));
  _expectAt(bellButton, bell, 'the bell', within: 4);
  expect(shuffleButton.left - bellButton.right, closeTo(12, 1));
  final connection = tester.getRect(find.byType(SampleConnection));
  expect(connection.right, closeTo(1240, 1));

  final page = tester.getRect(find.byType(SampleWidePage));
  expect(page.top, closeTo(64, 2));
  expect(page.width, scene.isQueueOpen ? 866 : 1280);
}

void _expectBottomBar(WidgetTester tester, _Scene scene) {
  if (scene.hasSelectBar) {
    _expectAt(
      tester.getRect(find.byType(SampleWideSelectBar)),
      const Rect.fromLTRB(0, 726, 1280, 800),
      'the bar of the page',
    );
    return;
  }

  final queue = _buttonOf(scene.isPlaying ? 'Queue 7' : 'Queue');
  _expectAt(
    tester.getRect(queue),
    const Rect.fromLTWH(1090, 747, 126, 44),
    'Queue',
  );
  expect(tester.widget<Button>(queue).kind, switch (scene) {
    _Scene(isQueueOpen: true) => ButtonKind.primary,
    _Scene(isPlaying: false) => ButtonKind.quiet,
    _ => ButtonKind.outlined,
  });
  if (scene.isPlaying) {
    _expectAt(
      tester.getRect(_buttonOf('Now playing')),
      const Rect.fromLTWH(912, 747, 164, 44),
      'Now playing',
    );
    _expectAt(
      tester.getRect(find.byType(SamplePlayerControls)),
      const Rect.fromLTRB(40, 738, 898, 800),
      'the controls',
    );
  }
  if (scene.hasDialog) {
    final dimmed = find.byKey(const ValueKey('dimmed'));
    expect(tester.getRect(dimmed).bottom, 738);
  }
}
