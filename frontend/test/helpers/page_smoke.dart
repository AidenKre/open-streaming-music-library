import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/sign.dart';

import 'app_fonts.dart';
import 'osml_app.dart';
import 'pump_app.dart';
import 'sample_bell.dart';

/// Shows [page] in each of [states], in the fonts of the app and with nothing
/// moving, and fails where one of these does not hold:
///
/// - nothing overflows, and nothing else goes wrong while it is drawn;
/// - a screen reader gets words for every [Sign]: its own label, or that of the
///   control it stands in. Blank ones are none;
/// - with the system's text at 200% every text is drawn at 130%.
///
/// The first two are looked at with the text at 100% and at 130%, and all of
/// them in every width: in windows of 390, 430 and 1280 pixels and of each of
/// [moreWidths], and in a place of 840 and of 760 pixels in a wide window, as
/// beside the docked queue.
///
/// The first is also looked at in a window that has no size yet, as at a start
/// on Android.
///
/// The page is placed as in the frame of the app: its [PageFrameScope] has a
/// place for the bottom slot, which is shown below the page, and below the wide
/// class a stand-in for the bell.
///
/// [states] are by name: one at least for each kind of [LoadStatus], which
/// [statusOf] reads from a state, and one for each other state that the page
/// can be in, such as selecting. A kind that has none fails before anything is
/// drawn. [statusOf] is null for a section that has no [LoadStatus].
///
/// [overridesFor] brings the page into a state. It gives the page fakes for its
/// state provider and its commands provider.
///
/// Every failure is a [TestFailure]. It names the kind of [LoadStatus] that is
/// missing, as `EmptyStatus`, or the state, the width and the size of the text
/// at which something is wrong. Afterwards the page is out of the tree, and the
/// window and the size of the text are as they were.
Future<void> smokePage<S>(
  WidgetTester tester, {
  required Widget page,
  required Map<String, S> states,
  required LoadStatus Function(S state)? statusOf,
  required List<Override> Function(S state) overridesFor,
  List<double> moreWidths = const [],
}) async {
  if (statusOf != null) _expectEachKind(states.values.map(statusOf));
  if (states.isEmpty) fail('There is no state to look at the page in.');
  await tester.runAsync(loadAppFonts);

  final TestFlutterView(:physicalSize, :devicePixelRatio) = tester.view;
  final textScale = tester.platformDispatcher.textScaleFactor;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  try {
    for (final MapEntry(key: name, value: state) in states.entries) {
      Widget inFrame(double pageWidth) => ProviderScope(
        overrides: overridesFor(state),
        child: osmlApp(.dark, _Frame(pageWidth: pageWidth, child: page)),
      );
      await _smokeWithoutSize(tester, state: name, page: inFrame(0));
      for (final room in _roomsOf(moreWidths)) {
        await _smokeIn(
          tester,
          room,
          state: name,
          page: () => inFrame(room.page),
        );
      }
    }
  } finally {
    await teardownTree(tester);
    tester.view
      ..physicalSize = physicalSize
      ..devicePixelRatio = devicePixelRatio;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
  }
}

/// The kinds of [LoadStatus].
enum _StatusKind {
  loading(LoadingStatus),
  empty(EmptyStatus),
  error(ErrorStatus),
  ready(ReadyStatus);

  const _StatusKind(this.type);

  factory _StatusKind.of(LoadStatus status) => switch (status) {
    LoadingStatus() => loading,
    EmptyStatus() => empty,
    ErrorStatus() => error,
    ReadyStatus() => ready,
  };

  final Type type;
}

void _expectEachKind(Iterable<LoadStatus> statuses) {
  final missing = _StatusKind.values.toSet().difference({
    for (final status in statuses) _StatusKind.of(status),
  });
  if (missing.isEmpty) return;
  fail('No state has: ${missing.map((kind) => kind.type).join(', ')}.');
}

/// The width of a page and that of the window it is in.
typedef _Room = ({double page, double window});

Set<_Room> _roomsOf(List<double> moreWidths) => {
  for (final width in [390.0, 430.0, 1280.0, ...moreWidths])
    (page: width, window: width),
  for (final width in [840.0, 760.0]) (page: width, window: 1280),
};

/// The size of the text at which texts stop growing.
const _largestText = 1.3;

Future<void> _smokeIn(
  WidgetTester tester,
  _Room room, {
  required String state,
  required Widget Function() page,
}) async {
  final isWide = OsmlLayout.forWidth(room.window).atLeast(.wide);
  final sizes = <double, _TextSizes>{};
  for (final textScale in [1.0, _largestText, 2.0]) {
    // The page before must not see the new window.
    await teardownTree(tester);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = Size(room.window, isWide ? 800 : 844);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    final errors = await _show(tester, page());

    sizes[textScale] = _textSizesOn(tester);
    final faults = [
      if (textScale > _largestText)
        ..._wrongTexts(
          sizes[textScale]!,
          plain: sizes[1.0]!,
          largest: sizes[_largestText]!,
        ),
      ...errors.map((error) => '$error'),
      if (errors.isEmpty && textScale <= _largestText) ..._silentSigns(tester),
    ];
    if (faults.isEmpty) continue;
    fail(
      "In the state '$state', ${room.page.round()} wide, with the text at "
      '${(textScale * 100).round()}%:\n${faults.join('\n')}',
    );
  }
}

/// Android can start an app in a window that has no size yet.
Future<void> _smokeWithoutSize(
  WidgetTester tester, {
  required String state,
  required Widget page,
}) async {
  await teardownTree(tester);
  tester.view.physicalSize = Size.zero;
  tester.platformDispatcher.textScaleFactorTestValue = 1;
  final errors = await _show(tester, page);
  if (errors.isEmpty) return;
  fail(
    "In the state '$state', in a window without a size:\n"
    '${errors.join('\n')}',
  );
}

/// Draws [page] and returns what went wrong meanwhile.
Future<List<FlutterErrorDetails>> _show(
  WidgetTester tester,
  Widget page,
) async {
  final errors = <FlutterErrorDetails>[];
  final report = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await tester.pumpWidget(page);
    // For what a page does once its first frame is drawn.
    await tester.pump();
  } finally {
    FlutterError.onError = report;
  }
  return errors;
}

/// The signs that a screen reader has no words for.
Iterable<String> _silentSigns(WidgetTester tester) sync* {
  for (final element in find.byType(Sign).evaluate()) {
    final sign = element.widget as Sign;
    if (sign.label.trim().isNotEmpty) continue;
    final spoken = tester.semantics.find(
      find.byElementPredicate((other) => other == element),
    );
    final data = spoken.getSemanticsData();
    final isControl =
        data.flagsCollection.isButton || data.hasAction(SemanticsAction.tap);
    if (isControl && data.label.trim().isNotEmpty) continue;
    yield "A screen reader has no words for the sign '${sign.sign.name}'.";
  }
}

/// The sizes each text is drawn at, by its characters.
typedef _TextSizes = Map<String, Set<double>>;

_TextSizes _textSizesOn(WidgetTester tester) {
  final sizes = <String, Set<double>>{};

  void add(InlineSpan span, TextStyle inherited, TextScaler scaler) {
    if (span is! TextSpan) return;
    final style = inherited.merge(span.style);
    if (span.text case final text? when text.trim().isNotEmpty) {
      (sizes[text] ??= {}).add(scaler.scale(style.fontSize!));
    }
    for (final part in span.children ?? const <InlineSpan>[]) {
      add(part, style, scaler);
    }
  }

  const unstyled = TextStyle(fontSize: kDefaultFontSize);
  for (final object in tester.allRenderObjects) {
    switch (object) {
      case RenderParagraph(:final text, :final textScaler):
      case RenderEditable(:final text?, :final textScaler):
        add(text, unstyled, textScaler);
    }
  }
  return sizes;
}

/// The texts of [sizes] that are not [_largestText] times as large as in
/// [plain]. One that is cut or put another way there is held to its size in
/// [largest].
Iterable<String> _wrongTexts(
  _TextSizes sizes, {
  required _TextSizes plain,
  required _TextSizes largest,
}) sync* {
  for (final MapEntry(key: text, value: drawn) in sizes.entries) {
    final right =
        plain[text]?.map((size) => size * _largestText) ??
        largest[text] ??
        const <double>[];
    for (final size in drawn) {
      if (right.any((other) => (other - size).abs() < 0.01)) continue;
      yield "The text '$text' is drawn at $size, not at "
          '${right.isEmpty ? 'the size it has at 130%' : right.join(' or ')}.';
    }
  }
}

/// Stands in for the frame of the app: the page is [pageWidth] wide, at the
/// left, and its bottom slot goes along the whole window below it.
class _Frame extends StatefulWidget {
  const _Frame({required this.pageWidth, required this.child});

  final double pageWidth;
  final Widget child;

  @override
  State<_Frame> createState() => _FrameState();
}

class _FrameState extends State<_Frame> {
  final _place = BottomSlotPlace();
  final _area = PanelArea();

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  // The layout builder is around the page and the place of its slot, see
  // [PageBottomSlot].
  @override
  Widget build(BuildContext context) => OsmlMotion(
    allowed: false,
    child: OsmlLayoutBuilder(
      builder: (_, layout) => PageFrameScope(
        place: _place,
        panelArea: _area,
        bell: layout.atLeast(.wide) ? null : const SampleBell(count: 3),
        child: Column(
          crossAxisAlignment: .stretch,
          children: [
            Expanded(
              child: Align(
                alignment: .topLeft,
                child: SizedBox(
                  width: widget.pageWidth,
                  height: double.infinity,
                  child: widget.child,
                ),
              ),
            ),
            BottomSlotView(place: _place),
          ],
        ),
      ),
    ),
  );
}
