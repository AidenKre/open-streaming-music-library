import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/dismiss_button.dart';
import 'package:frontend/ui/design/more_notices_row.dart';
import 'package:frontend/ui/design/notice_banner.dart';
import 'package:frontend/ui/design/notice_sign.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'print_piece.dart';

final _banner = find.byType(NoticeBanner);
final _row = find.byType(MoreNoticesRow);

/// How far the frame of the x is from the left edge of the banner.
double _framesLeft(WidgetTester tester) {
  final frame = find.descendant(
    of: find.byType(DismissButton),
    matching: find.byType(Box),
  );
  return tester.getTopLeft(frame).dx - tester.getTopLeft(_banner).dx;
}

NoticeBanner _notice({
  NoticeSeverity severity = .warning,
  String title = 'Offline',
  String? detail,
  WorkProgress? progress,
  VoidCallback? onDismiss,
}) => NoticeBanner(
  severity: severity,
  title: title,
  detail: detail,
  progress: progress,
  onDismiss: onDismiss ?? () {},
);

MoreNoticesRow _more(
  int count, {
  VoidCallback? onTap,
  VoidCallback? onDismiss,
}) => MoreNoticesRow(
  count: count,
  onTap: onTap ?? () {},
  onDismiss: onDismiss ?? () {},
);

void main() {
  setUpAll(loadAppFonts);

  _severityTests();
  _progressTests();
  _bannerPressTests();
  _bannerTapTests();
  _bannerLayoutTests();
  _rowPressTests();
  _rowWordTests();
  _rowPaintedTests();
}

void _severityTests() {
  for (final severity in NoticeSeverity.values) {
    final (OsmlSign sign, OsmlColor ink, String word) = switch (severity) {
      .info => (.info, .firstInk, 'Information'),
      .warning => (.close, .warning, 'Warning'),
      .error => (.attention, .error, 'Error'),
    };
    testWidgets('a banner of the severity ${severity.name} has its band and '
        'sign in one ink, and a screen reader hears it first', (tester) async {
      await pumpPiece(
        tester,
        _notice(severity: severity, title: 'Notice', detail: 'What it is.'),
        width: 370,
      );

      final color = OsmlTokens.dark.color(ink);
      expect(
        typedIn(tester, _banner),
        '${sign.characters}NoticeWhatitis.${OsmlSign.close.characters}',
      );
      expect(textStylesIn(tester, _banner).first.color, color);
      final painting = await paintingOf(tester);
      for (final y in [4.0, 29.0, 54.0]) {
        expect(painting.colorAt(Offset(3, y)), color, reason: 'at $y');
      }
      expect(
        painting.colorAt(const Offset(9, 29)),
        OsmlTokens.dark.color(.panel),
      );
      expect(spokenLabels(tester), [
        '$word\nNotice\nWhat it is.',
        'Dismiss Notice',
      ]);
    });
  }
}

void _progressTests() {
  testWidgets('a banner has a bar below its texts while work is under way, '
      'also at 0 and while the part is unknown, and else none', (tester) async {
    final bar = find.byType(ProgressBar);
    for (final (part, percent) in [(0.0, '0%'), (0.4, '40%'), (null, '')]) {
      await pumpPiece(
        tester,
        _notice(
          severity: .info,
          title: 'Uploading 12 files',
          detail: '5 are done',
          progress: (part: part),
        ),
        width: 370,
      );

      expect(tester.widget<ProgressBar>(bar).value, part);
      expect(spokenNode('Uploading 12 files').value, percent);
      expect(spokenLabels(tester), [
        'Information\nUploading 12 files\n5 are done',
        'Uploading 12 files',
        'Dismiss Uploading 12 files',
      ], reason: percent);
      final texts = linesOf(tester, _banner);
      final detail = texts.singleWhere((line) => line.text == '5 are done');
      final place = tester.getRect(bar).shift(-tester.getTopLeft(_banner));
      expect(place.top, greaterThanOrEqualTo(detail.rect.bottom - 2));
      expect(place.left, closeTo(detail.rect.left, 3));
      final size = tester.getSize(_banner);
      expect(place.bottom, lessThanOrEqualTo(size.height));
      final frame = _framesLeft(tester);
      expect(place.right, lessThanOrEqualTo(frame), reason: 'left of the x');
    }

    await pumpPiece(tester, _notice(title: 'Uploading 12 files'), width: 370);
    expect(typedIn(tester, _banner), contains('Uploading12files'));
    expect(bar, findsNothing);
  });
}

void _bannerPressTests() {
  testWidgets('the x of a banner is a full target and the only part of it '
      'that dismisses', (tester) async {
    var dismissed = 0;
    await showPressables(tester, [
      SizedBox(width: 370, child: _notice(onDismiss: () => dismissed++)),
    ]);

    await tester.tapAt(tester.getTopLeft(_banner) + const Offset(3, 29));
    await tester.tap(find.text('Offline', findRichText: true));
    expect(dismissed, 0);

    final target = tester.getRect(find.byType(DismissButton));
    expect(target.size, const Size(48, 48));
    await tester.tapAt(target.topLeft + const Offset(1, 1));
    expect(dismissed, 1);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(dismissed, 2);
    tester.semantics.tap(find.semantics.byLabel('Dismiss Offline'));
    expect(dismissed, 3);
    expect(spokenNode('Dismiss Offline'), isSemantics(isButton: true));
  });

  testWidgets('a press on the paper of a banner reaches neither its x nor what '
      'is behind it', (tester) async {
    var (behind, dismissed) = (0, 0);
    await showPressables(tester, [
      SizedBox(
        width: 370,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => behind++,
              ),
            ),
            _notice(onDismiss: () => dismissed++),
          ],
        ),
      ),
    ]);

    final corner = tester.getTopLeft(_banner);
    for (final place in const [Offset(3, 29), Offset(250, 50)]) {
      await tester.tapAt(corner + place);
      expect((behind, dismissed), (0, 0), reason: '$place');
    }
  });
}

void _bannerTapTests() {
  testWidgets('a banner that leads on is one button for all but its x', (
    tester,
  ) async {
    var (taps, dismissed) = (0, 0);
    await showPressables(tester, [
      SizedBox(
        width: 370,
        child: NoticeBanner(
          severity: .warning,
          title: 'Offline',
          detail: 'Only downloads play',
          onTap: () => taps++,
          onDismiss: () => dismissed++,
        ),
      ),
    ]);

    const spoken = 'Warning\nOffline\nOnly downloads play';
    // The one node that a screen reader stops at for all but the x.
    final whole = find.semantics.byPredicate(
      (node) =>
          !node.isMergedIntoParent && node.getSemanticsData().label == spoken,
    );
    expect(whole.evaluate().single, isSemantics(isButton: true));
    await tester.tapAt(tester.getTopLeft(_banner) + const Offset(3, 29));
    await tester.tap(find.text('Offline', findRichText: true));
    expect((taps, dismissed), (2, 0));
    await tester.tap(find.byType(DismissButton));
    expect((taps, dismissed), (2, 1));
    tester.semantics.tap(whole);
    expect((taps, dismissed), (3, 1));
  });
}

void _bannerLayoutTests() {
  testWidgets('a banner is as high with a title alone as with a detail, and '
      'the title alone stands in the middle', (tester) async {
    for (final (detail, middle) in [(null, 29.0), ('Nothing plays.', 18.0)]) {
      await pumpPiece(tester, _notice(detail: detail), width: 370);

      expect(tester.getSize(_banner), const Size(370, 58), reason: '$detail');
      final title = linesOf(
        tester,
        _banner,
      ).singleWhere((line) => line.text == 'Offline');
      expect(title.rect.center.dy, closeTo(middle, 2), reason: '$detail');
    }
  });

  testWidgets('the texts of a banner grow with the system up to 130%, and '
      'long ones go on in more lines beside the x', (tester) async {
    const title = 'This library belongs to another server';
    const detail = 'Network features are paused until you change the server.';
    final sizes = <double, List<Size>>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      await pumpPiece(tester, _notice(detail: 'All.'), textScale: scale);
      sizes[scale] = textSizesIn(tester, _banner);
    }
    for (final (index, size) in sizes[1.0]!.indexed) {
      expect(sizes[1.3]![index].width, closeTo(size.width * 1.3, 2));
    }
    expect(sizes[2.0], sizes[1.3]);

    await pumpPiece(
      tester,
      _notice(title: title, detail: detail),
      width: 370,
      textScale: 1.3,
    );

    expect(tester.takeException(), isNull);
    final lines = linesOf(tester, _banner);
    final size = tester.getSize(_banner);
    final besideTheX = Rect.fromLTRB(
      6,
      0,
      _framesLeft(tester),
      size.height,
    ).inflate(0.1);
    final texts = lines.where((line) => line.text.length > 1);
    for (final (:text, :rect) in texts) {
      expect(besideTheX.expandToInclude(rect), besideTheX, reason: text);
    }
    expect(texts.map((line) => line.text).join(' '), '$title $detail');
  });
}

void _rowPressTests() {
  testWidgets('the row of more notices is pressed anywhere but on its x, '
      'which only dismisses', (tester) async {
    final reports = <String>[];
    await showPressables(tester, [
      SizedBox(
        width: 370,
        child: _more(
          2,
          onTap: () => reports.add('row'),
          onDismiss: () => reports.add('x'),
        ),
      ),
    ]);
    final row = tester.getRect(_row);
    final x = tester.getRect(find.byType(DismissButton));
    expect(x.width, 48);

    for (final (at, report) in [
      (row.centerLeft + const Offset(2, 0), 'row'),
      (row.center, 'row'),
      (x.centerLeft - const Offset(2, 0), 'row'),
      (x.centerLeft + const Offset(2, 0), 'x'),
      (x.center, 'x'),
    ]) {
      reports.clear();
      await tester.tapAt(at);
      expect(reports, [report], reason: '$at');
    }

    reports.clear();
    for (var i = 0; i < 2; i++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.space);
    }
    expect(reports, ['row', 'x']);

    reports.clear();
    for (final label in [
      '2 more notifications',
      'Dismiss 2 more notifications',
    ]) {
      tester.semantics.tap(find.semantics.byLabel(label));
      expect(spokenNode(label), isSemantics(isButton: true));
    }
    expect(reports, ['row', 'x']);
  });
}

void _rowWordTests() {
  testWidgets('the row counts its notices, in fewer words where the room is '
      'short, and a screen reader always hears all of them', (tester) async {
    for (final (count, width, textScale, words) in [
      (2, 370.0, 1.0, '2 more notifications'),
      (1, 370.0, 1.0, '1 more notification'),
      (12, 336.0, 1.0, '12 more notifications'),
      (2, 270.0, 1.0, '2 more'),
      (1, 200.0, 1.0, '1 more'),
      (2, 370.0, 1.3, '2 more notifications'),
      (2, 300.0, 1.3, '2 more'),
    ]) {
      final reason = '$count in $width at $textScale';
      await pumpPiece(tester, _more(count), width: width, textScale: textScale);

      expect(tester.takeException(), isNull, reason: reason);
      final lines = linesOf(tester, _row)
        ..sort((a, b) => a.rect.left.compareTo(b.rect.left));
      expect(lines.map((line) => line.text), [
        OsmlSign.add.characters,
        words,
        OsmlSign.forward.characters,
        OsmlSign.close.characters,
      ], reason: reason);
      final all = '$count more notification${count == 1 ? '' : 's'}';
      expect(spokenLabels(tester), [all, 'Dismiss $all'], reason: reason);
    }
  });

  testWidgets('the words and signs of the row grow with the system up to '
      '130%', (tester) async {
    final sizes = <double, List<Size>>{};
    for (final scale in [1.0, 1.3, 2.0]) {
      await pumpPiece(tester, _more(2), width: 600, textScale: scale);
      sizes[scale] = textSizesIn(tester, _row);
    }

    for (final (index, size) in sizes[1.0]!.indexed) {
      expect(sizes[1.3]![index].width, closeTo(size.width * 1.3, 2));
    }
    expect(sizes[2.0], sizes[1.3]);
  });
}

void _rowPaintedTests() {
  testWidgets('the frame of the row goes on round its x', (tester) async {
    await pumpPiece(tester, _more(2), width: 370, tokens: plainInks);

    final frame = (await paintingOf(tester)).boundsOf(yellowInk)!;
    expect(frame.right, closeTo(370, 5));
  });
}
