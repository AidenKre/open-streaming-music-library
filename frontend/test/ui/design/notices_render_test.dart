import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dismiss_button.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/more_notices_row.dart';
import 'package:frontend/ui/design/notice_banner.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/tooltip.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/state_renders.dart';
import 'approved_notices.dart';
import 'print_piece.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _wideLargeTextTests();
  _toastSheetTests();
  _noticeSheetTests();
  _tooltipTests();
}

void _approvedTests() {
  for (final page in approvedNotices) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      testWidgets('the notices of the ${page.name} page at '
          '${page.screen.width.round()} stand where the approved ones do, '
          '$theme', (tester) async {
        await captureRenders(
          tester,
          page: 'notices_${page.name}',
          state: theme,
          widths: [page.screen.width],
          height: page.screen.height,
          builder: (_) => osmlApp(tokens, _ApprovedPlaces(page)),
          beforeCapture: (tester) => tester.pump(),
        );

        expect(tester.takeException(), isNull);
        for (final (index, part) in page.parts.indexed) {
          _expectAsApproved(tester, find.byKey(ValueKey(index)), part);
        }
      });
    }
  }
}

/// The parts of [page], each where the approved picture has it.
class _ApprovedPlaces extends StatelessWidget {
  const _ApprovedPlaces(this.page);

  final ApprovedNotices page;

  @override
  Widget build(BuildContext context) => OsmlLayoutBuilder(
    builder: (_, _) => Stack(
      children: [
        for (final (index, part) in page.parts.indexed)
          Positioned.fromRect(
            key: ValueKey(index),
            rect: part.at,
            child: part.part,
          ),
      ],
    ),
  );
}

/// How far a letter may stand from its approved place. The approved pages set
/// the same sign in sizes up to one and a half pixels apart.
const _tolerance = 3.0;

void _expectAsApproved(WidgetTester tester, Finder shown, DrawnNotice part) {
  final lines = linesOf(tester, shown)
    ..sort((a, b) {
      final byLeft = a.rect.left.round().compareTo(b.rect.left.round());
      return byLeft != 0 ? byLeft : a.rect.top.compareTo(b.rect.top);
    });
  expect(
    lines.map((line) => line.text),
    part.lines.map((line) => line.text),
    reason: 'each text in one line, from the left',
  );
  for (final (index, drawn) in part.lines.indexed) {
    final rect = lines[index].rect;
    final reason = '${drawn.text} at $rect';
    expect(rect.left, closeTo(drawn.left, _tolerance), reason: reason);
    expect(rect.width, closeTo(drawn.width, _tolerance), reason: reason);
    expect(rect.center.dy, closeTo(drawn.middle, 2.5), reason: reason);
  }

  final pressedAtTheEnd = find.descendant(
    of: shown,
    matching: find.byWidgetPredicate(
      (part) => part is Button || part is DismissButton,
    ),
  );
  final endTarget =
      tester.getCenter(pressedAtTheEnd) - tester.getTopLeft(shown);
  expect(endTarget.dx, closeTo(part.endTarget.dx, 2));
  expect(endTarget.dy, closeTo(part.endTarget.dy, 1));
}

/// The parts of the approved wide pages with large text, each as wide as there
/// and as high as it wants to be.
void _wideLargeTextTests() {
  const screen = Size(1280, 800);
  final parts = [
    for (final page in approvedNotices)
      if (page.screen == screen) ...page.parts,
  ];
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the notices of the wide pages grow with text at 130%, '
        '$theme', (tester) async {
      await captureRenders(
        tester,
        page: 'notices_wide',
        state: theme,
        widths: [screen.width],
        textScales: const [1.3],
        height: screen.height,
        builder: (_) => osmlApp(tokens, _wideSheetOf(parts)),
        beforeCapture: (tester) => tester.pump(),
      );

      expect(tester.takeException(), isNull);
      for (final (index, part) in parts.indexed) {
        final shown = find.byKey(ValueKey(index));
        final size = tester.getSize(shown);
        expect(size.width, part.at.width);
        expect(size.height, greaterThanOrEqualTo(part.at.height));
        final lines = linesOf(tester, shown);
        // Only the detail of the banner needs a second line.
        final more = part.part is NoticeBanner ? 1 : 0;
        expect(lines, hasLength(part.lines.length + more));
        final inside = (Offset.zero & size).inflate(0.1);
        for (final (:text, :rect) in lines) {
          expect(inside.expandToInclude(rect), inside, reason: text);
        }
      }
    });
  }
}

Widget _wideSheetOf(List<DrawnNotice> parts) => OsmlLayoutBuilder(
  builder: (_, _) => Padding(
    padding: const EdgeInsets.all(20),
    child: Column(
      crossAxisAlignment: .start,
      spacing: 20,
      children: [
        for (final (index, part) in parts.indexed)
          SizedBox(
            key: ValueKey(index),
            width: part.at.width,
            child: part.part,
          ),
      ],
    ),
  ),
);

/// The parts of a sheet below each other, as wide as on a phone.
Widget _sheetOf(List<Widget> parts) => OsmlLayoutBuilder(
  builder: (_, _) => Padding(
    padding: const EdgeInsets.all(10),
    child: Column(crossAxisAlignment: .stretch, spacing: 20, children: parts),
  ),
);

/// Draws a sheet of [parts] in both themes and at both text sizes, and expects
/// that all of them fit on the page.
void _drawSheet(String name, List<Widget> Function() parts, Type kind) {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('every $name fits a phone at both text sizes, $theme', (
      tester,
    ) async {
      await captureState(
        tester,
        page: name,
        state: theme,
        enter: enterWithoutInput,
        builder: (_) => osmlApp(tokens, _sheetOf(parts())),
        expectInState: (textScale) {
          expect(tester.takeException(), isNull, reason: 'at $textScale');
          const screen = Rect.fromLTWH(0, 0, 390, 844);
          final shown = find.byType(kind);
          for (var i = 0; i < shown.evaluate().length; i++) {
            final place = tester.getRect(shown.at(i));
            expect(place.width, 370);
            expect(place.height, greaterThanOrEqualTo(58));
            expect(screen.expandToInclude(place), screen);
          }
        },
      );
    });
  }
}

void _toastSheetTests() {
  Toast toast(String title, {String? detail, bool hasButton = false}) => Toast(
    key: ValueKey((title, detail, hasButton)),
    title: title,
    detail: detail,
    action: hasButton ? (label: 'Undo', sign: .undo, onTap: () {}) : null,
    onEnd: () {},
  );

  _drawSheet(
    'toast',
    () => [
      toast('5 added tracks cleared.'),
      toast('“Hollow Road” plays next.', detail: 'After “Night Drive”.'),
      toast('5 added tracks cleared.', hasButton: true),
      toast(
        '“Hollow Road” plays next.',
        detail: 'After “Night Drive”.',
        hasButton: true,
      ),
      toast(
        '“A Long Way Down to the Harbour Lights” plays next.',
        detail: 'After “The Last Train Out of Lantern Coast”.',
        hasButton: true,
      ),
    ],
    Toast,
  );
}

void _noticeSheetTests() {
  NoticeBanner notice(
    NoticeSeverity severity,
    String title, {
    String? detail,
    double? progress,
  }) => NoticeBanner(
    severity: severity,
    title: title,
    detail: detail,
    progress: progress,
    onDismiss: () {},
  );

  _drawSheet(
    'notice',
    () => [
      notice(.info, '3 downloads changed on the server'),
      notice(.info, 'Uploading 12 files', detail: '5 are done', progress: 0.4),
      notice(
        .error,
        'Different server',
        detail:
            'This library belongs to another server. Network features are '
            'paused.',
      ),
      notice(.warning, 'Offline', detail: 'Only 70 downloaded tracks can play'),
      MoreNoticesRow(count: 2, onTap: () {}, onDismiss: () {}),
    ],
    NoticeBanner,
  );
}

void _tooltipTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a tooltip is drawn under the button a mouse is over, at both '
        'text sizes, $theme', (tester) async {
      await captureState(
        tester,
        page: 'tooltip',
        state: theme,
        enter: _hoverNext,
        builder: (_) => osmlApp(
          tokens,
          Align(
            alignment: const Alignment(0, -0.8),
            child: Tooltip(
              message: 'Next track',
              child: RoundButton(
                sign: .next,
                label: 'Next track',
                size: .large,
                onTap: () {},
              ),
            ),
          ),
        ),
        expectInState: (textScale) {
          expect(tester.takeException(), isNull);
          final message = find.text('Next track', findRichText: true);
          final button = tester.getRect(find.byType(RoundButton));
          expect(
            tester.getRect(message).top,
            greaterThanOrEqualTo(button.bottom),
            reason: 'at $textScale',
          );
        },
      );
    });
  }
}

Future<AsyncCallback> _hoverNext(WidgetTester tester) async {
  final mouse = await mouseAt(
    tester,
    tester.getCenter(find.byType(RoundButton)),
  );
  await tester.pumpAndSettle();
  return mouse.removePointer;
}
