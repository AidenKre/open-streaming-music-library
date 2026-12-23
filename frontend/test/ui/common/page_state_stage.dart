import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/page_state.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/painted_pixels.dart';
import '../design/page_stage.dart';
import '../design/print_piece.dart';

/// What a [PageStateStage] keeps for a press on 'Try again'.
const tryAgain = 'try again';

/// The name of the button in the header of a [PageStateStage].
const headerPart = 'header';

final pageStateFinder = find.byType(PageState);

/// The page of a [PageStateStage], with its header.
final pageFinder = find.byType(PageTemplate);

/// Every button, also one that has to be scrolled to.
final buttonsFinder = find.byType(Button, skipOffstage: false);

/// The label and the sign of the button for [action].
({String label, OsmlSign? sign}) drawnAs(PageAction action) => switch (action) {
  .uploadFiles => (label: 'Upload files', sign: .add),
  .browseServer => (label: 'Browse server', sign: null),
  .playOffline => (label: 'Play offline', sign: null),
  .shuffleDownloaded => (label: 'Shuffle downloaded', sign: .shuffle),
  .retrySync => (label: 'Retry sync', sign: null),
};

/// The button called [label], also one that has to be scrolled to.
Finder buttonCalled(String label) => find.byWidgetPredicate(
  (widget) => widget is Button && widget.label == label,
  skipOffstage: false,
);

/// Presses the button called [label], wherever on its page it is.
Future<void> pressButton(WidgetTester tester, String label) async {
  final button = buttonCalled(label);
  await tester.ensureVisible(button);
  await tester.pump();
  await tester.tap(button);
  await tester.pump();
}

/// The labels of all buttons, in the order of the page.
List<String> buttonLabels(WidgetTester tester) => [
  for (final button in tester.widgetList<Button>(buttonsFinder)) button.label,
];

/// The page template with a [PageState] as its body, in a new window of [size].
class PageStateStage {
  PageStateStage(
    this._tester, {
    this.size = compactWindow,
    this.allowsMotion = false,
    this.ground,
    this.besidePage = 0,
  }) : _stage = PageStage(_tester, size: size);

  final WidgetTester _tester;
  final PageStage _stage;
  final Size size;
  final bool allowsMotion;

  /// What lies behind the page, null for the background of the theme.
  final Color? ground;

  /// How much of the window is not the page's but that of a queue on its right.
  final double besidePage;

  /// The actions the page has reported and each [tryAgain], in order.
  final reports = <Object>[];

  bool _isOpen = false;

  /// Shows [status], in the place of the one shown before.
  Future<void> show(
    LoadStatus status, {
    LoadingLook loading = const LoadingLook(),
    List<Widget> slivers = const [],
  }) async {
    if (!_isOpen) await _tester.pumpWidget(const SizedBox());
    _isOpen = true;
    await _stage.show(
      PageSpec(
        title: const PageTitle('Library'),
        headerButtons: [part(headerPart)],
        body: [
          PageState(
            status: status,
            loading: loading,
            onAction: reports.add,
            onTryAgain: () => reports.add(tryAgain),
            slivers: slivers,
          ),
        ],
      ),
      frame: (page) => OsmlMotion(
        allowed: allowsMotion,
        child: RepaintBoundary(
          key: _pictureKey,
          child: ColoredBox(
            color: ground ?? OsmlTokens.dark.color(.background),
            child: OsmlLayoutBuilder(
              builder: (_, _) => Padding(
                padding: EdgeInsets.only(right: besidePage),
                child: page,
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const _pictureKey = ValueKey('the picture of a page');

  Rect get window => Offset.zero & size;

  /// What the page shows now.
  Future<PaintedPixels> get pixels =>
      PaintedPixels.of(_tester, find.byKey(_pictureKey));

  /// Where the paper of the error card is seen.
  Future<Rect> get card async {
    final paper = OsmlTokens.dark.color(.panelAlt);
    return (await pixels).boundsOf(window, (color) => color == paper)!;
  }

  /// The room the body takes in the scroll view, and where it begins.
  ({double top, double height}) get body {
    final sliver = _tester.renderObject<RenderSliver>(pageStateFinder);
    return (
      top: sliver.constraints.precedingScrollExtent,
      height: sliver.geometry!.scrollExtent,
    );
  }

  ScrollPosition get position =>
      _tester.state<ScrollableState>(find.byType(Scrollable).first).position;
}

/// Where the line [words] stands on the page.
Rect lineOnPage(WidgetTester tester, String words) => linesOf(
  tester,
  pageFinder,
).singleWhere((line) => line.text == words, orElse: () => fail(words)).rect;

/// All that the page shows as text, line by line.
List<String> linesOnPage(WidgetTester tester) => [
  for (final (:text, rect: _) in linesOf(tester, pageFinder)) text,
];
