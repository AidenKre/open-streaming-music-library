import 'package:flutter/material.dart' show MaterialPageRoute;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';
import 'print_stage.dart';

const compactWindow = Size(390, 844);
const wideWindow = Size(1280, 800);

/// How high a [pageRow] is.
const rowHeight = 50.0;

/// The colour of a [pageRow], which nothing else has.
const rowColor = Color(0xFFFF0000);

/// A row of a page: a press finds it wherever it is not covered.
Widget pageRow(int row) => MetaData(
  metaData: row,
  behavior: HitTestBehavior.opaque,
  child: const ColoredBox(
    color: rowColor,
    child: SizedBox(width: double.infinity, height: rowHeight),
  ),
);

/// [count] rows, built as they are needed. Each one that is built is told to
/// [onBuild].
Widget pageRows(int count, {ValueChanged<int>? onBuild}) =>
    SliverFixedExtentList.builder(
      itemCount: count,
      itemExtent: rowHeight,
      itemBuilder: (_, row) {
        onBuild?.call(row);
        return pageRow(row);
      },
    );

Finder rowAt(int row) => find.byWidgetPredicate(
  (widget) => widget is MetaData && widget.metaData == row,
);

/// Something to put into a place of a page, found by [named].
Widget part(String name, {double width = 60, double height = 44}) => SizedBox(
  key: ValueKey(name),
  width: width,
  height: height,
  child: const ColoredBox(color: Color(0xFF00FF00), child: SizedBox.expand()),
);

/// Whether a press in the middle of the part [name] would meet it.
bool isSeen(String name) => named(name).hitTestable().evaluate().isNotEmpty;

/// The button that leaves the page, where a press meets it.
Finder exitButton([PageExit exit = PageExit.back]) =>
    find.bySemanticsLabel(exit.label).hitTestable();

/// An app that shows one page, on a window that is [compactWindow] unless
/// [size] says otherwise.
class PageStage {
  PageStage(this._tester, {this.size = compactWindow}) {
    useScreen(_tester, size: size, pixelRatio: 1);
    addTearDown(_page.dispose);
  }

  final WidgetTester _tester;
  final Size size;
  final _page = ValueNotifier<Widget>(const SizedBox());
  bool _isOpen = false;

  /// Puts [spec] on the page, to be drawn in the next frame. [frame] builds
  /// what is around the page, and has the same shape each time.
  void put(PageSpec spec, {Widget Function(Widget page)? frame}) {
    final page = PageTemplate(spec);
    _page.value = frame == null ? page : frame(page);
  }

  /// Puts [spec] on the page and draws one frame.
  Future<void> show(PageSpec spec, {Widget Function(Widget page)? frame}) {
    put(spec, frame: frame);
    if (_isOpen) return _tester.pump();
    _isOpen = true;
    return _tester.pumpWidget(_app(_shownPage));
  }

  /// Opens [spec] over another page, which shows the text [pageBelow], and
  /// returns its route.
  Future<PageRoute<void>> openOver(PageSpec spec) async {
    put(spec);
    _isOpen = true;
    await _tester.pumpWidget(_app(const Text(pageBelow)));
    final route = MaterialPageRoute<void>(
      builder: (_) => onGround(OsmlTokens.dark, _shownPage),
    );
    _tester.state<NavigatorState>(find.byType(Navigator)).push(route).ignore();
    await _tester.pumpAndSettle();
    return route;
  }

  static const pageBelow = 'the page below';

  /// Takes the page out of the tree, as another tab does.
  Future<void> showOtherTab() {
    _page.value = const SizedBox();
    return _tester.pump();
  }

  late final _shownPage = ValueListenableBuilder(
    valueListenable: _page,
    builder: (_, page, _) => page,
  );

  /// The frame of the app is what turns Escape into a way back.
  Widget _app(Widget home) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () => _tester
          .state<NavigatorState>(find.byType(Navigator))
          .maybePop()
          .ignore(),
    },
    child: osmlApp(OsmlTokens.dark, home),
  );

  /// The scroll position of the rows.
  ScrollPosition get position => Scrollable.of(
    _tester.element(
      find
          .byWidgetPredicate(
            (widget) => widget is MetaData && widget.metaData is int,
            skipOffstage: false,
          )
          .first,
    ),
  ).position;

  double get offset => position.pixels;

  /// Scrolls to [offset] and draws until nothing moves.
  Future<void> scrollTo(double offset) {
    position.jumpTo(offset);
    return _tester.pumpAndSettle();
  }

  /// The uppermost row that a press meets in the middle of the page, and where
  /// it is met first.
  ({int row, double top}) get firstRowSeen {
    for (var y = 0.5; y < size.height; y++) {
      final hit = _tester.hitTestOnBinding(Offset(size.width / 2, y));
      for (final HitTestEntry(:target) in hit.path) {
        if (target case RenderMetaData(metaData: final int row)) {
          return (row: row, top: y - 0.5);
        }
      }
    }
    fail('No row is in sight.');
  }
}
