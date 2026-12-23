import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';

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
/// Every one of them keeps clear of the safe areas that it is told of.
class FrameStage {
  FrameStage(this._tester, {List<double> banners = const []})
    : banners = [for (final height in banners) ValueNotifier(height)] {
    addTearDown(typed.dispose);
    addTearDown(focus.dispose);
  }

  final WidgetTester _tester;

  ShellTab tab = .home;
  int? queueCount;
  bool showsTopBar = false;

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

  /// How large each stand-in was last told to set a text of 10 pixels.
  final textSizes = <String, double>{};

  /// How often the page was made anew.
  int pagesMade = 0;

  /// The layout of a part of the page that is 120 pixels wide.
  late OsmlLayout layoutInPage;

  final typed = TextEditingController();
  final focus = FocusNode();

  /// Shows the frame as the fields say now, and draws until nothing changes.
  Future<void> show() async {
    await _tester.pumpWidget(osmlApp(.dark, _build()));
    await _tester.pumpAndSettle();
  }

  Widget _build() => Stack(
    fit: StackFit.expand,
    children: [
      AppFrame(
        tab: tab,
        onSelectTab: (tab) => heard.add('tab ${tab.name}'),
        queueCount: queueCount,
        showsTopBar: showsTopBar,
        topBarActions: [_button('settings', size: const Size.square(44))],
        bell: _button('bell', size: const Size(64, 44)),
        banners: [
          for (final (index, height) in banners.indexed)
            _Strip(
              key: ValueKey('banner $index'),
              height: height,
              buttons: [_button('dismiss $index')],
            ),
        ],
        miniPlayer: (_, openPlayer) => _Strip(
          key: const ValueKey('mini player'),
          height: miniPlayer,
          buttons: [
            _button('track', onTap: openPlayer),
            _button('pause'),
          ],
        ),
        onOpenPlayer: () => heard.add('open player'),
        onBottomHeightChanged: (height) {
          bottomHeights.add(height);
          _toastInset.value = height;
        },
        child: ValueListenableBuilder(
          valueListenable: isPageOpen,
          builder: (_, isOpen, _) => isOpen ? _Page(this) : const SizedBox(),
        ),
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

  PanelArea get area =>
      PageFrameScope.panelAreaOf(_tester.element(named('page')));

  /// Opens a sheet. Its cancel is heard, and closes it when [mayBeLeft] says
  /// so.
  Future<OpenPanel> openSheet({bool Function()? mayBeLeft}) async {
    final sheet = area.enter(
      blursPage: false,
      coversPlayer: false,
      cancel: () {
        heard.add('cancel');
        return mayBeLeft?.call() ?? true;
      },
      remove: () => heard.add('remove'),
    );
    await _tester.pumpAndSettle();
    return sheet;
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
/// the bell that it is given at its top right, and has a field to type in.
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
    stage.textSizes['page'] = MediaQuery.textScalerOf(context).scale(10);

    return Padding(
      padding: MediaQuery.viewInsetsOf(context),
      child: SafeArea(
        child: Stack(
          key: const ValueKey('page'),
          fit: StackFit.expand,
          children: [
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
