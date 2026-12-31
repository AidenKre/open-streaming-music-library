import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/touch_target.dart';
import 'package:frontend/ui/shell/app_frame.dart';
import 'package:frontend/ui/shell/queue_place.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';
import '../../helpers/test_container.dart';

/// Gives the window a size, safe areas and an on-screen keyboard, which takes
/// the safe area below it as a real one does.
void setWindow(
  WidgetTester tester,
  Size size, {
  EdgeInsets safeArea = EdgeInsets.zero,
  double keyboard = 0,
}) {
  FakeViewPadding fake(EdgeInsets insets) => FakeViewPadding(
    left: insets.left,
    top: insets.top,
    right: insets.right,
    bottom: insets.bottom,
  );
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size
    ..viewPadding = fake(safeArea)
    ..padding = fake(keyboard == 0 ? safeArea : safeArea.copyWith(bottom: 0))
    ..viewInsets = FakeViewPadding(bottom: keyboard);
  addTearDown(tester.view.reset);
}

/// An [AppFrame] with stand-ins for all that is given to it.
///
/// Each stand-in is found with [placeOf] by its name: 'page', 'bell',
/// 'settings' (the action of the top bar), 'banner 0' and on, 'mini player'
/// with the buttons 'track' and 'pause', and 'select bar', the page's own bar.
/// On a wide window there are also 'shuffle', 'connection', 'docked queue' with
/// the button 'hide', and 'controls' with the buttons of the mini player.
/// Every one of them keeps clear of the safe areas that it is told of.
///
/// The shown tab is that of the app's own navigation. The queue opens when the
/// frame asks for it. The settings let it rain only where that is asked for.
class FrameStage {
  FrameStage(
    this._tester, {
    List<double> banners = const [],
    bool allowsRain = false,
    this.page,
  }) : banners = [for (final height in banners) ValueNotifier(height)],
       container = testContainer(
         settings: const AppSettings().withValue(Setting.rain, allowsRain),
       ) {
    addTearDown(typed.dispose);
    addTearDown(focus.dispose);
  }

  final WidgetTester _tester;

  final ProviderContainer container;

  /// Stands in the place of the page that is found as 'page'.
  final Widget? page;
  int? queueCount;
  bool showsTopBar = false;
  bool isPlaying = true;
  final isQueueOpen = ValueNotifier(false);

  /// The buttons in the top bar that are given as its actions.
  List<String> actions = ['settings'];

  /// The width of the stand-in for the bell.
  double bellWidth = 64;

  /// The heights of the stand-ins. A change draws only that one again, not the
  /// frame.
  final List<ValueNotifier<double>> banners;
  final miniPlayer = ValueNotifier<double>(56);

  /// Null while the page has no bar.
  final selectBar = ValueNotifier<double?>(null);
  final isPageOpen = ValueNotifier(true);

  /// What was pressed and called, in order.
  final heard = <String>[];

  /// The heights that the frame told, in order.
  final bottomHeights = <double>[];
  final _toastInset = ValueNotifier<double>(0);

  /// The places for the queue that the frame told, in order.
  final queuePlaces = <QueuePlace>[];

  /// The last one told when the frame asked for the queue.
  QueuePlace? placeWhenAsked;

  /// How large each stand-in was last told to set a text of 10 pixels.
  final textSizes = <String, double>{};

  /// Runs each time the page is built, while it is.
  VoidCallback? whileBuildingPage;

  /// How often the page was made anew.
  int pagesMade = 0;

  /// The layout of a part of the page that is 120 pixels wide.
  late OsmlLayout layoutInPage;

  final typed = TextEditingController();
  final focus = FocusNode();

  NavigationCommands get navigation =>
      container.read(navigationCommandsProvider);

  ShellTab get tab => container.read(navigationProvider).tab;
  set tab(ShellTab tab) => navigation.selectTab(tab);

  /// What waits in the effects queue.
  List<Effect> get effects => [
    for (final queued in container.read(effectsQueueProvider)) queued.effect,
  ];

  /// Shows the frame as the fields say now, and draws until nothing changes.
  Future<void> show() async {
    await _tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: osmlApp(.dark, _build()),
      ),
    );
    await _tester.pumpAndSettle();
  }

  /// Opens or closes the queue, as the app does.
  Future<void> openQueue({required bool isOpen}) async {
    isQueueOpen.value = isOpen;
    await _tester.pumpAndSettle();
  }

  Widget _build() => Stack(
    fit: StackFit.expand,
    children: [
      Consumer(
        builder: (_, ref, _) {
          final tab = ref.watch(navigationProvider.select((now) => now.tab));
          return ValueListenableBuilder(
            valueListenable: isQueueOpen,
            builder: (_, isQueueOpen, _) =>
                _frame(tab, isQueueOpen: isQueueOpen),
          );
        },
      ),
      // Builds anew at once when it is told a height, as the toasts do.
      ValueListenableBuilder(
        valueListenable: _toastInset,
        builder: (_, inset, _) => Positioned(
          bottom: inset,
          child: const SizedBox(key: ValueKey('toast')),
        ),
      ),
    ],
  );

  AppFrame _frame(ShellTab tab, {required bool isQueueOpen}) => AppFrame(
    tab: tab,
    onSelectTab: (tab) => heard.add('tab ${tab.name}'),
    queueCount: queueCount,
    topBar: showsTopBar ? .always : .wideOnly,
    markLettering: 'north radio',
    markLabel: 'The North Radio',
    topBarActions: [
      for (final action in actions)
        _button(action, size: const Size.square(44)),
    ],
    bell: _button('bell', size: Size(bellWidth, 44)),
    shuffleButton: _button('shuffle', size: const Size(201, 44)),
    connection: _button('connection', size: const Size(171, 18)),
    banners: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, height) in banners.indexed)
          _Strip(
            key: ValueKey('banner $index'),
            height: height,
            buttons: [_button('dismiss $index')],
          ),
      ],
    ),
    miniPlayer: (_, openPlayer) => _Strip(
      key: const ValueKey('mini player'),
      height: miniPlayer,
      buttons: _playerButtons(openPlayer),
    ),
    playerControls: (_, openPlayer) => Row(
      key: const ValueKey('controls'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final button in _playerButtons(openPlayer))
          Expanded(child: button),
      ],
    ),
    onOpenPlayer: () => heard.add('open player'),
    onPressNowPlaying: isPlaying ? () => heard.add('now playing') : null,
    onPressQueue: () => heard.add('queue'),
    isQueueOpen: isQueueOpen,
    dockedQueue: SafeArea(
      key: const ValueKey('docked queue'),
      child: Align(
        alignment: Alignment.topRight,
        child: _button('hide', size: const Size.square(44)),
      ),
    ),
    onAskForQueue: () {
      heard.add('ask for the queue');
      placeWhenAsked = queuePlaces.lastOrNull;
      this.isQueueOpen.value = true;
    },
    onQueuePlaceChanged: queuePlaces.add,
    onBottomHeightChanged: (height) {
      bottomHeights.add(height);
      _toastInset.value = height;
    },
    child:
        page ??
        ValueListenableBuilder(
          valueListenable: isPageOpen,
          builder: (_, isOpen, _) => isOpen ? _Page(this) : const SizedBox(),
        ),
  );

  List<Widget> _playerButtons(VoidCallback openPlayer) => [
    _button('track', onTap: openPlayer),
    _button('pause'),
  ];

  Widget _button(String name, {VoidCallback? onTap, Size? size}) => Pressable(
    key: ValueKey(name),
    onTap: onTap ?? () => heard.add(name),
    builder: (context, _) {
      textSizes[name] = MediaQuery.textScalerOf(context).scale(10);
      return Semantics(
        label: name,
        child: size == null
            ? const SizedBox.expand()
            : SizedBox.fromSize(size: size),
      );
    },
  );

  Rect placeOf(String name) => _tester.getRect(named(name));

  bool canPress(String name) => named(name).hitTestable().evaluate().isNotEmpty;

  /// Presses the middle of [name], or what lies over it, and returns what was
  /// heard of it.
  Future<List<String>> press(String name) => pressAt(placeOf(name).center);

  Future<List<String>> pressTab(ShellTab tab) =>
      pressAt(_tester.getCenter(find.text(tab.label)));

  Future<List<String>> pressAt(Offset place) async {
    heard.clear();
    await _tester.tapAt(place);
    await _tester.pumpAndSettle();
    return [...heard];
  }

  /// The panel area that the page finds.
  PanelArea get area => areaAt('page');

  /// The panel area that the stand-in [name] finds.
  PanelArea areaAt(String name) =>
      PageFrameScope.panelAreaOf(_tester.element(named(name)));

  /// Opens a sheet from the stand-in [from]. Its cancel is heard, and closes it
  /// when [mayBeLeft] says so.
  Future<OpenPanel> openSheet({
    String from = 'page',
    bool Function()? mayBeLeft,
  }) async {
    final sheet = enter(areaAt(from), mayBeLeft: mayBeLeft);
    await _tester.pumpAndSettle();
    return sheet;
  }

  /// Puts a sheet in [area] that is not drawn, in the midst of a build too.
  OpenPanel enter(
    PanelArea area, {
    bool coversPlayer = false,
    bool Function()? mayBeLeft,
  }) => area.enter(
    blursPage: false,
    coversPlayer: coversPlayer,
    cancel: () {
      heard.add('cancel');
      return mayBeLeft?.call() ?? true;
    },
    remove: () => heard.add('remove'),
  );

  /// Opens a real panel from the page, with the button 'done' in it.
  Future<void> showPanelAt(PanelPlace place) {
    unawaited(
      showPanel<void>(
        _tester.element(named('page')),
        place: place,
        builder: (_) => _button('done', size: const Size(200, 100)),
      ),
    );
    return _tester.pumpAndSettle();
  }

  /// The place of the part that has the keyboard focus.
  Rect get focusedPlace => FocusManager.instance.primaryFocus!.rect;

  /// Asks for the keyboard focus for the stand-in [name], and answers whether
  /// it has it.
  Future<bool> takesFocus(String name) async {
    final drawing = find.descendant(
      of: named(name),
      matching: find.byType(TouchTarget),
    );
    final node = Focus.of(_tester.element(drawing))..requestFocus();
    await _tester.pump();
    return node.hasPrimaryFocus;
  }
}

/// [buttons] side by side, in a strip that is as high as it is told.
class _Strip extends StatelessWidget {
  const _Strip({
    required super.key,
    required this.height,
    required this.buttons,
  });

  final ValueListenable<double> height;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: height,
    builder: (_, height, buttons) => SizedBox(
      width: double.infinity,
      height: height,
      child: height == 0 ? null : buttons,
    ),
    child: SafeArea(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final button in buttons) Expanded(child: button)],
      ),
    ),
  );
}

/// A page that keeps clear of the keyboard and the safe areas by itself, draws
/// the bell that it is given at its top right, and has a field to type in. A
/// part of it is named after the shown tab: 'page of home'.
class _Page extends StatefulWidget {
  const _Page(this.stage);

  final FrameStage stage;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  @override
  void initState() {
    super.initState();
    widget.stage.pagesMade++;
  }

  @override
  Widget build(BuildContext context) {
    final stage = widget.stage;
    stage.whileBuildingPage?.call();
    stage.textSizes['page'] = MediaQuery.textScalerOf(context).scale(10);

    return Padding(
      padding: MediaQuery.viewInsetsOf(context),
      child: SafeArea(
        child: Stack(
          key: const ValueKey('page'),
          fit: StackFit.expand,
          children: [
            Consumer(
              builder: (_, ref, _) {
                final tab = ref.watch(navigationProvider).tab;
                return SizedBox(key: ValueKey('page of ${tab.name}'));
              },
            ),
            stage._button('play'),
            Positioned(
              left: 0,
              top: 0,
              width: 120,
              child: OsmlLayoutBuilder(
                builder: (_, layout) {
                  stage.layoutInPage = layout;
                  return _fieldWithBar(stage);
                },
              ),
            ),
            if (PageFrameScope.bellOf(context) case final bell?)
              Align(alignment: Alignment.topRight, child: bell),
          ],
        ),
      ),
    );
  }

  Widget _fieldWithBar(FrameStage stage) => ValueListenableBuilder(
    valueListenable: stage.selectBar,
    builder: (_, height, field) => PageBottomSlot(
      slot: height == null
          ? null
          : _Strip(
              key: const ValueKey('select bar'),
              height: ValueNotifier(height),
              buttons: [stage._button('add')],
            ),
      child: field!,
    ),
    child: EditableText(
      controller: stage.typed,
      focusNode: stage.focus,
      style: const TextStyle(fontSize: 14),
      cursorColor: const Color(0xFFFFFFFF),
      backgroundCursorColor: const Color(0xFF000000),
    ),
  );
}
