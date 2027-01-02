import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';

const compactWindow = Size(390, 844);
const wideWindow = Size(1280, 800);

/// A mini player of 56 pixels above tabs of 56.
const ClearHeights compactBar = (bar: 112, tabs: 56);
const ClearHeights wideBar = (bar: 62, tabs: 0);

/// A frame as the app has one: a page in a navigator of its own, which a panel
/// covers, and below it a bar.
class PanelFrame extends StatefulWidget {
  const PanelFrame({
    super.key,
    required this.heights,
    required this.page,
    required this.bar,
  });

  final ClearHeights heights;
  final Widget page;
  final Widget bar;

  @override
  State<PanelFrame> createState() => PanelFrameState();
}

class PanelFrameState extends State<PanelFrame> {
  final area = PanelArea();

  @override
  void initState() {
    super.initState();
    final (:bar, :tabs) = widget.heights;
    area.setHeights(bar: bar, tabs: tabs);
  }

  @override
  void dispose() {
    area.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PageFrameScope(
    panelArea: area,
    child: Stack(
      children: [
        Positioned.fill(
          bottom: widget.heights.bar,
          child: CoveredPage(
            area: area,
            child: Navigator(
              onGenerateRoute: (settings) => PageRouteBuilder<void>(
                settings: settings,
                pageBuilder: (_, _, _) => widget.page,
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: widget.heights.bar,
          child: widget.bar,
        ),
      ],
    ),
  );
}

/// An app with a page to open panels from. Its parts are pressables with a
/// name: 'page' fills the page, 'opener' stands at its top left corner, and
/// the bar is made of 'player' and, below it, 'tabs'.
class PanelStage {
  PanelStage(this._tester) {
    addTearDown(_hasOpener.dispose);
    addTearDown(_hasFrame.dispose);
  }

  final WidgetTester _tester;
  final parts = Pressables();

  /// What the panels were closed with, in that order.
  final answers = <Object?>[];

  /// The keys that nothing in the app used.
  final unusedKeys = <LogicalKeyboardKey>[];

  final _hasOpener = ValueNotifier(true);
  final _hasFrame = ValueNotifier(true);

  PanelArea get area =>
      _tester.state<PanelFrameState>(find.byType(PanelFrame)).area;

  /// Shows the app with the focus on the opener. With [heights] null the page
  /// has no frame and fills the window.
  Future<void> show({
    Size window = compactWindow,
    ClearHeights? heights = compactBar,
    OsmlTokens tokens = OsmlTokens.dark,
    Color ground = const Color(0xFF000000),
    TextScaler? textScaler,
  }) async {
    _tester.view.devicePixelRatio = 1;
    _tester.view.physicalSize = window;
    addTearDown(_tester.view.reset);
    final page = ColoredBox(color: ground, child: _page);
    final app = RepaintBoundary(
      key: UniqueKey(),
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _noteUnusedKey,
        child: osmlApp(
          tokens,
          ValueListenableBuilder(
            valueListenable: _hasFrame,
            builder: (_, hasFrame, _) => switch (heights) {
              _ when !hasFrame => const SizedBox.expand(),
              null => page,
              final heights => PanelFrame(
                heights: heights,
                page: page,
                bar: ColoredBox(color: ground, child: _barOf(heights)),
              ),
            },
          ),
        ),
      ),
    );
    await _tester.pumpWidget(
      textScaler == null
          ? app
          : MediaQuery(
              data: MediaQueryData.fromView(
                _tester.view,
              ).copyWith(textScaler: textScaler),
              child: app,
            ),
    );
    await _tester.pumpAndSettle();
    await focus('opener');
  }

  KeyEventResult _noteUnusedKey(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent) unusedKeys.add(event.logicalKey);
    return KeyEventResult.ignored;
  }

  late final _page = Stack(
    fit: StackFit.expand,
    children: [
      part('page'),
      Align(
        alignment: Alignment.topLeft,
        child: ValueListenableBuilder(
          valueListenable: _hasOpener,
          builder: (_, hasOpener, _) =>
              hasOpener ? part('opener') : const SizedBox(),
        ),
      ),
    ],
  );

  Widget _barOf(ClearHeights heights) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: Builder(
          builder: (context) => ValueListenableBuilder(
            valueListenable: PageFrameScope.panelAreaOf(
              context,
            ).isPlayerCovered,
            builder: (_, isCovered, player) =>
                ExcludeSemantics(excluding: isCovered, child: player),
            child: part('player'),
          ),
        ),
      ),
      SizedBox(height: heights.tabs, child: part('tabs')),
    ],
  );

  /// A pressable that says its [name] and notes its presses.
  Widget part(String name, {Size size = const Size(80, 48)}) =>
      parts(name, hasMenu: false, drawing: size, inside: Text(name));

  /// A panel of 200 by 200 pixels with parts of these [names].
  WidgetBuilder panelOf(List<String> names) =>
      (_) => SizedBox.square(
        dimension: 200,
        child: Column(children: [for (final name in names) part(name)]),
      );

  /// Opens a panel from the part [from].
  Future<void> open(
    WidgetBuilder builder, {
    PanelPlace place = PanelPlace.centred,
    String from = 'opener',
  }) {
    unawaited(
      showPanel<Object?>(
        contextOf(from),
        place: place,
        builder: builder,
      ).then(answers.add),
    );
    return _tester.pumpAndSettle();
  }

  BuildContext contextOf(String name) =>
      _tester.element(find.byKey(ValueKey('drawing of $name')));

  bool shows(String name) => named(name).evaluate().isNotEmpty;

  Future<void> focus(String name) {
    Focus.of(contextOf(name)).requestFocus();
    return _tester.pump();
  }

  /// The part that has the keyboard focus, null when none has.
  String? get focused => parts.states.keys
      .where((name) => shows(name) && Focus.of(contextOf(name)).hasPrimaryFocus)
      .singleOrNull;

  /// The parts a screen reader finds.
  Set<String> get spoken =>
      spokenLabels(_tester).toSet().intersection(parts.states.keys.toSet());

  Future<void> pressAt(
    Offset place, {
    PointerDeviceKind kind = PointerDeviceKind.touch,
  }) async {
    await _tester.tapAt(place, kind: kind);
    await _tester.pumpAndSettle();
  }

  Future<void> removeOpener() {
    _hasOpener.value = false;
    return _tester.pumpAndSettle();
  }

  Future<void> removeFrame() {
    _hasFrame.value = false;
    return _tester.pumpAndSettle();
  }

  /// The colour of the window at each of [places].
  Future<List<Color>> coloursAt(List<Offset> places) async {
    final pixels = await picture();
    return [
      for (final place in places)
        pixels.pixelsIn(place & const Size.square(1)).single.color,
    ];
  }

  Future<PaintedPixels> picture() =>
      PaintedPixels.of(_tester, find.byType(RepaintBoundary).first);
}

/// All that cancels a panel, by name.
final cancels = <String, Future<void> Function(WidgetTester tester)>{
  'back': (tester) => tester.binding.handlePopRoute(),
  'Escape': (tester) => tester.sendKeyEvent(LogicalKeyboardKey.escape),
  'the scrim': (tester) => tester.tapAt(onScrim),
  'a screen reader': (tester) async => tester.semantics.dismiss(
    find.semantics
        .byPredicate(
          (node) => node.getSemanticsData().hasAction(SemanticsAction.dismiss),
        )
        .first,
  ),
};

/// Beside a small panel, over the page of a compact window with its bar.
const onScrim = Offset(20, 700);

Future<void> goBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

/// What a screen reader says of the route that has come: the label that names
/// it.
String? spokenOnOpening() {
  SemanticsFlags flagsOf(SemanticsNode node) =>
      node.getSemanticsData().flagsCollection;
  final names = find.semantics
      .byPredicate((node) => flagsOf(node).namesRoute)
      .evaluate();
  for (final name in names) {
    for (SemanticsNode? node = name; node != null; node = node.parent) {
      if (flagsOf(node).scopesRoute) return name.label;
    }
  }
  return null;
}
